using System;
using System.IO;
using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Threading;

/// <summary>
/// Serves one in-memory pairing URI to one local harness connection.
/// No request or URI data is written to logs or standard output.
/// </summary>
public sealed class F3T10PairingBroker : IDisposable
{
    private const int MaxRequestBytes = 8192;
    private const int ClientTimeoutMilliseconds = 5000;
    private const int WorkerJoinTimeoutMilliseconds = 6500;
    private static readonly byte[] NotFoundBody = Encoding.ASCII.GetBytes("Not found");
    private static readonly byte[] MethodBody = Encoding.ASCII.GetBytes("Method not allowed");

    private readonly object sync = new object();
    private readonly TcpListener listener;
    private readonly string pairingUri;
    private readonly IPAddress expectedPeerAddress;
    private readonly Thread worker;
    private bool disposed;
    private bool requestServed;

    public F3T10PairingBroker(string uri, string bindIpv4, string expectedPeerIpv4)
    {
        if (String.IsNullOrEmpty(uri) || uri.IndexOf('\r') >= 0 || uri.IndexOf('\n') >= 0)
            throw new ArgumentException("A valid pairing URI is required.", "uri");

        IPAddress bindAddress = ParseIpv4(bindIpv4, "bindIpv4");
        if (IPAddress.IsLoopback(bindAddress) || bindAddress.Equals(IPAddress.Any))
            throw new ArgumentException("A non-loopback IPv4 bind address is required.", "bindIpv4");
        expectedPeerAddress = ParseIpv4(expectedPeerIpv4, "expectedPeerIpv4");

        pairingUri = uri;
        listener = new TcpListener(bindAddress, 0);
        listener.Start(1);
        Port = ((IPEndPoint)listener.LocalEndpoint).Port;
        worker = new Thread(ServeOneConnection);
        worker.IsBackground = true;
        worker.Name = "F3T10 pairing broker";
        worker.Start();
    }

    public int Port { get; private set; }

    public bool RequestServed
    {
        get { lock (sync) return requestServed; }
    }

    private void ServeOneConnection()
    {
        try
        {
            for (int attempt = 0; attempt < 3; attempt++)
            {
                using (TcpClient client = listener.AcceptTcpClient())
                {
                    client.ReceiveTimeout = ClientTimeoutMilliseconds;
                    client.SendTimeout = ClientTimeoutMilliseconds;
                    using (Timer watchdog = new Timer(state =>
                    {
                        try { ((TcpClient)state).Close(); } catch (Exception) { }
                    }, client, ClientTimeoutMilliseconds, Timeout.Infinite))
                    using (NetworkStream stream = client.GetStream())
                    {
                        IPEndPoint remote = client.Client.RemoteEndPoint as IPEndPoint;
                        if (remote == null || !remote.Address.Equals(expectedPeerAddress))
                        {
                            WriteResponse(stream, 404, "Not Found", NotFoundBody);
                            continue;
                        }

                        byte[] request = ReadRequestHeaders(stream);
                        if (!HasHeaderTerminator(request))
                        {
                            WriteResponse(stream, 404, "Not Found", NotFoundBody);
                            return;
                        }
                        int firstLineEnd = FindCrlf(request, 0);
                        if (firstLineEnd < 0)
                        {
                            WriteResponse(stream, 404, "Not Found", NotFoundBody);
                            return;
                        }

                        string requestLine = Encoding.ASCII.GetString(request, 0, firstLineEnd);
                        string[] parts = requestLine.Split(new char[] { ' ' }, StringSplitOptions.RemoveEmptyEntries);
                        if (parts.Length != 3)
                        {
                            WriteResponse(stream, 404, "Not Found", NotFoundBody);
                            return;
                        }
                        if (!String.Equals(parts[0], "GET", StringComparison.Ordinal))
                        {
                            WriteResponse(stream, 405, "Method Not Allowed", MethodBody);
                            return;
                        }
                        if (!String.Equals(parts[1], "/pairing", StringComparison.Ordinal))
                        {
                            WriteResponse(stream, 404, "Not Found", NotFoundBody);
                            return;
                        }

                        byte[] body = Encoding.UTF8.GetBytes(pairingUri);
                        WriteResponse(stream, 200, "OK", body);
                        lock (sync) requestServed = true;
                        return;
                    }
                }
            }
        }
        catch (Exception)
        {
            // Deliberately metadata-free: do not surface request bytes or URI.
        }
    }

    private static IPAddress ParseIpv4(string value, string parameterName)
    {
        IPAddress address;
        if (String.IsNullOrEmpty(value) || !IPAddress.TryParse(value, out address) ||
            address.AddressFamily != AddressFamily.InterNetwork)
            throw new ArgumentException("A valid IPv4 address is required.", parameterName);
        return address;
    }

    private static byte[] ReadRequestHeaders(Stream stream)
    {
        using (MemoryStream buffer = new MemoryStream())
        {
            int matched = 0;
            while (buffer.Length < MaxRequestBytes)
            {
                int value = stream.ReadByte();
                if (value < 0) break;
                buffer.WriteByte((byte)value);
                if ((matched == 0 && value == '\r') ||
                    (matched == 1 && value == '\n') ||
                    (matched == 2 && value == '\r') ||
                    (matched == 3 && value == '\n'))
                    matched++;
                else
                    matched = value == '\r' ? 1 : 0;
                if (matched == 4) break;
            }
            return buffer.ToArray();
        }
    }

    private static int FindCrlf(byte[] bytes, int start)
    {
        for (int i = start; i + 1 < bytes.Length; i++)
            if (bytes[i] == '\r' && bytes[i + 1] == '\n') return i;
        return -1;
    }

    private static bool HasHeaderTerminator(byte[] bytes)
    {
        for (int i = 0; i + 3 < bytes.Length; i++)
            if (bytes[i] == '\r' && bytes[i + 1] == '\n' &&
                bytes[i + 2] == '\r' && bytes[i + 3] == '\n') return true;
        return false;
    }

    private static void WriteResponse(Stream stream, int status, string reason, byte[] body)
    {
        string headers = "HTTP/1.1 " + status + " " + reason + "\r\n" +
            "Content-Type: text/plain; charset=utf-8\r\n" +
            "Content-Length: " + body.Length + "\r\n" +
            "Connection: close\r\n\r\n";
        byte[] headerBytes = Encoding.ASCII.GetBytes(headers);
        stream.Write(headerBytes, 0, headerBytes.Length);
        stream.Write(body, 0, body.Length);
        stream.Flush();
    }

    public void Dispose()
    {
        lock (sync)
        {
            if (disposed) return;
            disposed = true;
        }

        try { listener.Stop(); } catch (Exception) { }
        if (Thread.CurrentThread != worker && !worker.Join(WorkerJoinTimeoutMilliseconds))
        {
            // Stop usually releases Accept; this bounded second stop also closes
            // a client blocked in its finite-timeout read.
            try { listener.Stop(); } catch (Exception) { }
            worker.Join(1000);
        }
    }
}

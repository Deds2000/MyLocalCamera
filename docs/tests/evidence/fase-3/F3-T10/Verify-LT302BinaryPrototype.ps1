[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'

# In-memory synthetic-only prototype. Read is stream-based; no filesystem/device input.
if (-not ('Lt302BinaryPrototype' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.IO;
using System.Buffers.Binary;
public sealed class Lt302BinaryPrototype {
  static int ReadFramePart(Stream s, byte[] b, int count) {
    int n=0, r;
    while(n<count && (r=s.Read(b,n,count-n))>0) n+=r;
    return n;
  }
  public sealed class OneByteStream : MemoryStream {
    public OneByteStream(byte[] bytes) : base(bytes, false) {}
    public override int Read(byte[] b,int offset,int count) {
      return base.Read(b,offset,Math.Min(1,count));
    }
  }
  public static byte[] MakeFixture(int pid, byte[] p, ushort headerSize, uint lid) {
    byte[] b=new byte[28+p.Length];
    BinaryPrimitives.WriteUInt16LittleEndian(b.AsSpan(0,2),checked((ushort)p.Length));
    BinaryPrimitives.WriteUInt16LittleEndian(b.AsSpan(2,2),headerSize);
    BinaryPrimitives.WriteInt32LittleEndian(b.AsSpan(4,4),pid);
    BinaryPrimitives.WriteUInt32LittleEndian(b.AsSpan(20,4),lid);
    p.CopyTo(b,28);
    return b;
  }
  public static List<string> Parse(Stream s, bool stop) {
    var outc=new List<string>(); bool marked=false; int errors=0, fatals=0;
    byte[] h=new byte[28], p=new byte[4068];
    while(true) {
      int read=ReadFramePart(s,h,h.Length);
      if(read!=h.Length) {
        if(read==0) {
          if(stop && !marked) outc.Add("FAIL_MARKER_MISSING");
          else if(!stop) outc.Add("FAIL_STOP_MISSING");
          else outc.Add("PASS_STOP_EOF");
        } else outc.Add(stop?"FAIL_STOP_TRUNCATED_HEADER":"FAIL_EOF_TRUNCATED_HEADER");
        break;
      }
      ushort len=BinaryPrimitives.ReadUInt16LittleEndian(h.AsSpan(0,2));
      ushort hs=BinaryPrimitives.ReadUInt16LittleEndian(h.AsSpan(2,2));
      int pid=BinaryPrimitives.ReadInt32LittleEndian(h.AsSpan(4,4));
      uint lid=BinaryPrimitives.ReadUInt32LittleEndian(h.AsSpan(20,4));
      if(hs!=28 || pid<=0 || lid!=0 || len>p.Length || len+hs>5120) { outc.Add("FAIL_HEADER"); break; }
      if(ReadFramePart(s,p,len)!=len) { outc.Add(stop?"FAIL_STOP_TRUNCATED_PAYLOAD":"FAIL_EOF_TRUNCATED_PAYLOAD"); break; }
      if(len<3) { outc.Add("FAIL_TEXT"); break; }
      int te=Array.IndexOf(p,(byte)0,1,len-1), me=te<0?-1:Array.IndexOf(p,(byte)0,te+1,len-te-1);
      if(p[0]<2 || p[0]>7) { outc.Add("FAIL_PRIORITY"); break; }
      if(te<2 || me!=len-1) { outc.Add("FAIL_TEXT"); break; }
      string tag=System.Text.Encoding.UTF8.GetString(p,1,te-1);
      string msg=System.Text.Encoding.UTF8.GetString(p,te+1,me-te-1);
      if(msg.StartsWith("LT302_MARKER:",StringComparison.Ordinal)) {
        if(pid!=4242 || tag!="DeepLinkDispatchTest" || msg!="LT302_MARKER:6f8d2a10-473b-4f57-9ce1-4ae883c32201") {
          outc.Add("FAIL_MARKER_IDENTITY"); break;
        }
        if(marked) { outc.Add("FAIL_DUPLICATE_MARKER"); break; }
        if(p[0]!=4) { outc.Add("FAIL_MARKER_PRIORITY"); break; }
        marked=true; outc.Add("MARKER");
      } else if(pid==4242 && marked && (p[0]==6 || p[0]==7)) {
        if(p[0]==6) errors++; else fatals++;
      }
    }
    outc.Add("E="+errors); outc.Add("F="+fatals);
    return outc;
  }
}
'@
}
function New-Record([int]$ProcessId,[byte[]]$Payload,[int]$HeaderSize=28,[int]$Lid=0) {
    return ,([Lt302BinaryPrototype]::MakeFixture($ProcessId,$Payload,$HeaderSize,$Lid))
}
function Text-Payload([int]$Priority,[string]$Tag,[string]$Message,[bool]$TerminalNul=$true) {
    $t=[Text.Encoding]::UTF8.GetBytes("$Tag`0$Message")
    $p=[byte[]]::new(1+$t.Length+[int]$TerminalNul); $p[0]=[byte]$Priority; $t.CopyTo($p,1); return ,$p
}
function Join-Bytes([object[]]$Records) {
    $m=[IO.MemoryStream]::new()
    try { foreach($r in $Records){$m.Write($r,0,$r.Length)}; return ,$m.ToArray() }
    finally { $m.Dispose() }
}
function Assert-Result($Actual,[string]$Name,[string[]]$Expected) {
    if (($Actual -join ',') -cne ($Expected -join ',')) { throw "VERIFY_FAILED_$Name" }
}

# Literal LE frame (declared payload=5) is independent of the writer/parser.
$literal=[byte[]](5,0,28,0,0x92,0x10,0,0,1,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,4,0x58,0,0x4d,0)
$marker=New-Record 4242 (Text-Payload 4 'DeepLinkDispatchTest' 'LT302_MARKER:6f8d2a10-473b-4f57-9ce1-4ae883c32201')
$pre=New-Record 4242 (Text-Payload 6 'Other' 'before')
$d=New-Record 4242 (Text-Payload 3 'DeepLinkDispatchTest' 'debug')
$w=New-Record 4242 (Text-Payload 5 'DeepLinkDispatchTest' 'warning')
$foreign=New-Record 99 (Text-Payload 7 'Other' 'foreign')
$e=New-Record 4242 (Text-Payload 6 'DeepLinkDispatchTest (worker)' "after`nline")
$f=New-Record 4242 (Text-Payload 7 'DeepLinkDispatchTest' 'fatal')
$bytes=Join-Bytes @($literal,$pre,$marker,$d,$w,$foreign,$e,$f)
$expected=@('MARKER','PASS_STOP_EOF','E=1','F=1')
Assert-Result ([Lt302BinaryPrototype]::Parse([IO.MemoryStream]::new($bytes),$true)) 'COALESCED' $expected
Assert-Result ([Lt302BinaryPrototype]::Parse([Lt302BinaryPrototype+OneByteStream]::new($bytes),$true)) 'BYTEWISE' $expected
Assert-Result ([Lt302BinaryPrototype]::Parse([IO.MemoryStream]::new($bytes),$false)) 'MARKED_WITHOUT_STOP' @('MARKER','FAIL_STOP_MISSING','E=1','F=1')

$cutHeader=[byte[]]::new(9)
$cutPayload=New-Record 4242 ([byte[]](4,1,2,3))
$cutPayload=$cutPayload[0..30] # valid header declares four bytes, only three follow
foreach($stop in @($false,$true)) {
    $suffix=if($stop){'STOP'}else{'EOF'}
    Assert-Result ([Lt302BinaryPrototype]::Parse([IO.MemoryStream]::new($cutHeader),$stop)) "CUT_HEADER_$suffix" @("FAIL_${suffix}_TRUNCATED_HEADER",'E=0','F=0')
    Assert-Result ([Lt302BinaryPrototype]::Parse([IO.MemoryStream]::new($cutPayload),$stop)) "CUT_PAYLOAD_$suffix" @("FAIL_${suffix}_TRUNCATED_PAYLOAD",'E=0','F=0')
}
Assert-Result ([Lt302BinaryPrototype]::Parse([IO.MemoryStream]::new([byte[]]@()),$false)) 'NO_STOP_CLEAN' @('FAIL_STOP_MISSING','E=0','F=0')
Assert-Result ([Lt302BinaryPrototype]::Parse([IO.MemoryStream]::new($literal),$true)) 'STOP_WITHOUT_MARKER' @('FAIL_MARKER_MISSING','E=0','F=0')
$partial=Join-Bytes @($marker,$e,$f,$cutHeader)
Assert-Result ([Lt302BinaryPrototype]::Parse([IO.MemoryStream]::new($partial),$true)) 'MARKED_PARTIAL' @('MARKER','FAIL_STOP_TRUNCATED_HEADER','E=1','F=1')
Assert-Result ([Lt302BinaryPrototype]::Parse([IO.MemoryStream]::new($marker),$true)) 'STOP_REQUIRES_MARKER' @('MARKER','PASS_STOP_EOF','E=0','F=0')
Assert-Result ([Lt302BinaryPrototype]::Parse([IO.MemoryStream]::new((New-Record 4242 (Text-Payload 4 'T' 'm') 27)),$true)) 'BAD_LAYOUT' @('FAIL_HEADER','E=0','F=0')
Assert-Result ([Lt302BinaryPrototype]::Parse([IO.MemoryStream]::new((New-Record 4242 (Text-Payload 4 'T' 'm' $false))),$true)) 'MISSING_NUL' @('FAIL_TEXT','E=0','F=0')
Assert-Result ([Lt302BinaryPrototype]::Parse([IO.MemoryStream]::new((New-Record 4242 (Text-Payload 4 'T' 'm') 28 2)),$true)) 'BAD_LID' @('FAIL_HEADER','E=0','F=0')
Assert-Result ([Lt302BinaryPrototype]::Parse([IO.MemoryStream]::new((Join-Bytes @($marker,$marker))),$true)) 'DUPLICATE' @('MARKER','FAIL_DUPLICATE_MARKER','E=0','F=0')
Assert-Result ([Lt302BinaryPrototype]::Parse([IO.MemoryStream]::new((New-Record 4242 (Text-Payload 6 'DeepLinkDispatchTest' 'LT302_MARKER:6f8d2a10-473b-4f57-9ce1-4ae883c32201'))),$true)) 'FAKE_MARKER' @('FAIL_MARKER_PRIORITY','E=0','F=0')
Write-Output 'synthetic prototype checks: PASS; source/fixtures only, no device input or LT acceptance'

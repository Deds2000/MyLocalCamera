// Logica de comparacao de SID do servidor do pipe (sem registro/pipe).
#include "localcamera/peer_check.h"
#include "test_support.h"

using namespace localcamera;

int main() {
  bool ok = true;
  const std::wstring sid = L"S-1-5-21-1-2-3-1001";
  ok &= Expect(EvaluatePeer(sid, sid) == PeerVerdict::Accept, "igual aceita");
  ok &= Expect(EvaluatePeer(sid, L"s-1-5-21-1-2-3-1001") == PeerVerdict::Accept,
               "sem diferenciar maiusculas");
  ok &= Expect(EvaluatePeer(sid, L"S-1-5-21-1-2-3-1002") == PeerVerdict::Reject,
               "diferente rejeita");
  ok &= Expect(EvaluatePeer(sid, L"S-1-5-21-1-2-3-100") == PeerVerdict::Reject,
               "prefixo rejeita");
  ok &= Expect(EvaluatePeer(sid, L"") == PeerVerdict::Reject,
               "servidor desconhecido com SID exigido rejeita");
  ok &= Expect(EvaluatePeer(L"", sid) == PeerVerdict::AcceptUnverified,
               "valor ausente: aceita sem verificar");
  ok &= Expect(EvaluatePeer(L"", L"") == PeerVerdict::AcceptUnverified,
               "ausente e desconhecido: modo dev");
  return ok ? 0 : 1;
}

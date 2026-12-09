#pragma once

#include <string>

namespace localcamera {

// Verificacao do servidor do pipe (anti "pipe squatting"). O instalador
// (F4-T06) grava HKLM\SOFTWARE\LocalCamera, REG_SZ "AllowedUserSid".
enum class PeerVerdict {
  Accept,            // SID do servidor confere com o permitido
  AcceptUnverified,  // valor ausente (modo dev): aceita, mas marca
  Reject             // valor presente e SID diferente/desconhecido
};

// Funcao pura (testavel sem registro). `allowedSid` vazio = valor ausente.
// `serverSid` vazio = nao foi possivel obter o dono do processo servidor.
// Comparacao de SIDs em texto, sem diferenciar maiusculas.
PeerVerdict EvaluatePeer(const std::wstring& allowedSid,
                         const std::wstring& serverSid) noexcept;

}  // namespace localcamera

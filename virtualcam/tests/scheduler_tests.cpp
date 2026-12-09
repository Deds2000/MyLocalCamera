// UT-4.02/03/04: placeholder e scheduler com relogio virtual (sem Sleep).
#include <cstdint>
#include <vector>

#include "localcamera/frame_scheduler.h"
#include "localcamera/placeholder.h"
#include "test_support.h"

using namespace localcamera;

namespace {

// Relogio virtual: monotonico controlado pelo teste. `civilUs` simula o
// relogio do sistema (que pode voltar); o scheduler nao tem acesso a ele.
class VirtualClock final : public IClock {
 public:
  std::int64_t NowUs() const noexcept override { return nowUs; }
  std::int64_t nowUs = 5'000'000;
  std::int64_t civilUs = 1'700'000'000'000'000;
};

constexpr std::uint32_t kW = 64, kH = 48;

SchedulerConfig SmallConfig() {
  SchedulerConfig c;
  c.width = kW;
  c.height = kH;
  return c;
}

void Push(LatestFrameSlot& slot, std::int64_t arrivalUs, std::uint64_t seq,
          std::uint8_t fill,
          std::uint32_t w = kW, std::uint32_t h = kH,
          std::uint64_t ptsUs = 0) {
  std::vector<std::uint8_t> data(Nv12PayloadBytes(w, h), fill);
  slot.Publish(FrameHeader{w, h, kFormatNv12, seq, ptsUs}, arrivalUs, data);
}

}  // namespace

int main() {
  bool ok = true;

  // UT-4.02: placeholder 1920x1080, tamanho e planos.
  const auto ph = MakePlaceholderNv12(1920, 1080);
  ok &= Expect(ph.size() == 1920u * 1080u * 3u / 2u, "tamanho do placeholder");
  ok &= Expect(ph[0] == 24, "canto superior esquerdo e fundo (Y)");
  ok &= Expect(ph[540u * 1920u + 960u] != 24, "centro tem a lente (Y)");
  const std::size_t uv = 1920u * 1080u;
  ok &= Expect(ph[uv] == 128 && ph[uv + 1] == 128, "UV do fundo neutro");
  const std::size_t centerUv = uv + 270u * 1920u + 960u;
  ok &= Expect(ph[centerUv] != 128 || ph[centerUv + 1] != 128,
               "UV do centro tem cor");
  ok &= Expect(MakePlaceholderNv12(1919, 1080).empty(), "dimensao impar");
  {  // copia com stride
    std::vector<std::uint8_t> dst(80u * 48u * 3u / 2u, 0);
    auto small = MakePlaceholderNv12(kW, kH);
    ok &= Expect(CopyNv12ToStrided(small.data(), kW, kH, dst.data(),
                                   dst.size(), 80),
                 "copia com stride");
    ok &= Expect(dst[80u * 48u] == small[kW * kH], "UV copiado na linha 0");
    ok &= Expect(!CopyNv12ToStrided(small.data(), kW, kH, dst.data(),
                                    dst.size() - 1, 80),
                 "buffer pequeno rejeitado");
  }

  // UT-4.03: novo -> repete ate 1 s -> placeholder.
  {
    VirtualClock clock;
    LatestFrameSlot slot;
    FrameScheduler sched(slot, clock, SmallConfig());
    ok &= Expect(sched.Next().kind == FrameKind::Placeholder,
                 "sem nenhum quadro: placeholder");
    Push(slot, clock.nowUs, 1, 0x55);
    auto f = sched.Next();
    ok &= Expect(f.kind == FrameKind::New && f.seq == 1 && f.data[0] == 0x55,
                 "quadro novo e usado");
    clock.nowUs += 33'333;
    f = sched.Next();
    ok &= Expect(f.kind == FrameKind::Repeat && f.seq == 1 && f.data[0] == 0x55,
                 "atraso curto repete o ultimo");
    clock.nowUs += 966'667;  // exatamente 1 s desde a chegada
    ok &= Expect(sched.Next().kind == FrameKind::Repeat,
                 "ate 1 s inclusive ainda repete");
    clock.nowUs += 1;
    f = sched.Next();
    ok &= Expect(f.kind == FrameKind::Placeholder && f.size == kW * kH * 3 / 2,
                 "apos 1 s: placeholder");
    Push(slot, clock.nowUs, 2, 0x77);
    f = sched.Next();
    ok &= Expect(f.kind == FrameKind::New && f.seq == 2 && f.data[0] == 0x77,
                 "novo quadro volta apos placeholder");
    // dimensao errada e descartada e nao troca o ultimo bom
    Push(slot, clock.nowUs, 3, 0x11, 32, 32);
    clock.nowUs += 10'000;
    f = sched.Next();
    ok &= Expect(f.kind == FrameKind::Repeat && f.seq == 2,
                 "quadro de dimensao errada e ignorado");
  }

  // Janela de repeticao conta da chegada (Publish), nao do consumo.
  {
    VirtualClock clock;
    LatestFrameSlot slot;
    FrameScheduler sched(slot, clock, SmallConfig());
    Push(slot, clock.nowUs, 9, 0x33);  // chega em t0
    clock.nowUs += 1'500'000;          // consumido 1,5 s depois
    auto f = sched.Next();
    ok &= Expect(f.kind == FrameKind::New, "quadro atrasado ainda e usado");
    clock.nowUs += 1;
    ok &= Expect(sched.Next().kind == FrameKind::Placeholder,
                 "repeticao expira 1 s apos a chegada, nao apos o consumo");
  }

  // UT-4.04: timestamps nunca decrescem; relogio civil/pts do app nao importam.
  {
    VirtualClock clock;
    LatestFrameSlot slot;
    FrameScheduler sched(slot, clock, SmallConfig());
    std::int64_t last = 0;
    bool mono = true;
    for (int i = 0; i < 300; ++i) {
      if (i % 10 == 0) {
        Push(slot, clock.nowUs, static_cast<std::uint64_t>(i), 1, kW, kH,
             i % 20 == 0 ? 1'000'000 : 5);  // pts do app indo e voltando
      }
      clock.civilUs -= 3'600'000'000;  // relogio civil recua 1 h por tick
      if (i % 50 == 49) clock.nowUs += 0;  // monotonico parado: ainda cresce
      else clock.nowUs += 33'333;
      const auto f = sched.Next();
      if (f.timestamp100ns <= last) mono = false;
      last = f.timestamp100ns;
    }
    ok &= Expect(mono, "timestamps estritamente crescentes");
    // Paradas do relogio avancam 1 frame cada (6 paradas): limite de avanco.
    ok &= Expect(last >= clock.nowUs * 10 &&
                     last <= clock.nowUs * 10 + 7 * 333'333,
                 "timestamp acompanha o relogio monotonico");
    const std::int64_t before = clock.nowUs;
    clock.civilUs -= 86'400'000'000;  // salto civil de -1 dia
    const auto f = sched.Next();
    ok &= Expect(clock.nowUs == before && f.timestamp100ns > last,
                 "salto do relogio civil nao afeta o agendamento");
  }
  {  // Entrega cadenciada (F4-T03): grade absoluta de 30 fps.
    constexpr std::int64_t kPeriod = 333'333;
    std::int64_t due = 0;
    bool has = false;
    std::int64_t first = 0;
    for (int i = 0; i < 300; ++i) {  // despertar sempre 0,4 ms atrasado
      const std::int64_t sent = has ? due + 4'000 : 1'000'000;
      if (!has) {
        first = sent;
      }
      due = NextDeliveryDue(has, due, sent, kPeriod);
      has = true;
    }
    ok &= Expect(due == first + 300 * kPeriod,
                 "atraso do despertar nao se acumula (30 fps exatos)");
    const std::int64_t stalled = due + 5 * kPeriod;  // parada de 5 periodos
    ok &= Expect(NextDeliveryDue(true, due, stalled, kPeriod) ==
                     stalled + kPeriod,
                 "parada longa reancora sem rajada");
    ok &= Expect(NextDeliveryDue(false, 0, 7, kPeriod) == 7 + kPeriod,
                 "primeira entrega ancora no envio");
  }
  return ok ? 0 : 1;
}

# Composição de vídeo NV12

Esta especificação é a definição única da composição CPU usada por preview e
câmera virtual. Entrada e saída são NV12 limitado, Y seguido de UV intercalado.
Entrada precisa ter largura e altura positivas e pares, dados tightly packed,
sem stride adicional. Saída é sempre 1920×1080 (3.110.400 bytes). Valores
letterbox são Y=0 e U=V=128; o UV neutro não é zero.

## Ordem e geometria

1. Some `rotationHint` e rotação do usuário (cada uma em 0/90/180/270), módulo
   360. Outras rotações são rejeitadas. Em 90/270, largura/altura giradas trocam.
2. Espelhe horizontalmente no espaço já rotacionado.
3. Ajuste ao canvas segundo `contain` (padrão) ou `cover`.
4. Preencha antes com preto e escreva a região escalada/recortada.

Para dimensões giradas `sw×sh` e canvas `cw×ch`, `contain` escolhe o menor fator
entre `cw/sw` e `ch/sh`; `cover` escolhe o maior. As comparações usam produtos
inteiros de 128 bits; dimensões derivadas são truncadas por divisão inteira
(floor). `contain` mantém a dimensão limitante exata e trunca a outra. Para
`cover`, o canvas é integralmente coberto; a janela de origem é centralizada e
eventual pixel ímpar excedente fica à direita/baixo. A amostragem usa vizinho
mais próximo: após somar o recorte central à coordenada local de destino,
multiplica-se pela extensão de origem e divide-se pela extensão escalada, com
divisão inteira. O espelho horizontal ocorre no raster escalado antes do
recorte; quando o corte é ímpar, o pixel excedente à direita/baixo continua
determinístico.

Offset da região é `floor((canvas - região)/2)` em cada eixo. Se o espaço livre
for ímpar, o pixel extra fica à direita/baixo. NV12 não representa borda de
croma com precisão sub-2×2: cada célula UV que intersecta a região usa a amostra
do ponto superior esquerdo da célula projetado na origem; células externas
permanecem neutras. Isso define de modo estável dimensões geométricas ímpares.
As entradas ímpares são rejeitadas explicitamente porque não são NV12 tightly
packed válido segundo este contrato.

Exemplos:

| Entrada | Fit | Região de saída |
|---|---|---|
| 1920×1080 (16:9) | contain/cover | x=0, y=0, 1920×1080 |
| 1440×1080 (4:3) | contain | x=240, y=0, 1440×1080 |
| 1440×1080 (4:3) | cover | x=0, y=0, 1920×1080; recorte central vertical (topo/base) da origem |
| 1080×1920 (retrato) | contain | x=656, y=0, 607×1080 |
| 1080×1920 (retrato) | cover | x=0, y=0, 1920×1080; recorte central vertical da origem |

Os offsets acima usam floor; diferenças ímpares de um pixel entre margens são
intencionais e determinísticas. UT-3.04 usa 4:3 com barras pares e verifica
simetria exata.

## Interface futura

`ComposeInfo` retorna a região efetivamente escrita e rotação aplicada, sem
acoplar a função a backend. Uma GPU/PiP (Fase 7, cancelada em 2026-12-16) poderá consumir a mesma
geometria/ordem, mas esta implementação e seus resultados são CPU-only.

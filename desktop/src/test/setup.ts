import "@testing-library/jest-dom/vitest";

// jsdom não implementa ResizeObserver; o Radix Slider (via react-use-size)
// o exige ao montar. Stub mínimo para os testes de RTL (F6-T05).
if (typeof globalThis.ResizeObserver === "undefined") {
  globalThis.ResizeObserver = class {
    observe(): void {}
    unobserve(): void {}
    disconnect(): void {}
  } as unknown as typeof ResizeObserver;
}

// jsdom também não tem pointer capture nem scrollIntoView; o Radix Select
// usa os dois ao abrir/selecionar opções (F6-T05).
Element.prototype.hasPointerCapture = () => false;
Element.prototype.setPointerCapture = () => {};
Element.prototype.releasePointerCapture = () => {};
Element.prototype.scrollIntoView = () => {};

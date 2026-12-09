// Compare real desktop preview pixels across Android controls. Only scores leave the WebView.
(() => {
  const side = 24;
  const sample = document.createElement("canvas");
  sample.width = sample.height = side;
  const ctx = sample.getContext("2d", { willReadFrequently: true });
  let previous;
  window.samplePresentation = (stage) => {
    const preview = document.querySelector('[data-testid="preview-image"]');
    if (!preview || !ctx || !preview.width || !preview.height) return null;
    // The JPEG fills the preview canvas. Undo its 16:9 contain bars before comparing directions.
    ctx.drawImage(preview, 0, 0, side, side);
    const full = ctx.getImageData(0, 0, side, side).data;
    let edgeLight = 0;
    for (let y = 0; y < side; y++) {
      for (const x of [1, 3, side - 4, side - 2]) {
        const i = 4 * (side * y + x);
        edgeLight += full[i] + full[i + 1] + full[i + 2];
      }
    }
    const portrait = edgeLight / (side * 4 * 3) < 1;
    if (portrait) {
      const width = preview.width * (9 / 16) ** 2;
      ctx.drawImage(preview, (preview.width - width) / 2, 0, width, preview.height, 0, 0, side, side);
    }
    const pixels = ctx.getImageData(0, 0, side, side).data;
    let result = { portrait };
    if (previous) {
      const scores = { unchanged: 0, clockwise: 0, counterclockwise: 0, mirror: 0 };
      for (let y = 0; y < side; y++) {
        for (let x = 0; x < side; x++) {
          const i = y * side + x;
          const positions = [i, (side - 1 - x) * side + y, x * side + side - 1 - y, y * side + side - 1 - x];
          Object.keys(scores).forEach((name, index) => {
            for (let c = 0; c < 3; c++) {
              scores[name] += Math.abs(pixels[4 * i + c] - previous.pixels[4 * positions[index] + c]);
            }
          });
        }
      }
      for (const name of Object.keys(scores)) scores[name] /= side * side * 3;
      const { [stage]: expected, ...alternatives } = scores;
      const runnerUp = Math.min(...Object.values(alternatives));
      const shapeMatches = stage === "mirror" ? portrait === previous.portrait : portrait !== previous.portrait;
      result = { portrait, scores, verified: shapeMatches && expected + 2 < runnerUp && expected < 0.8 * runnerUp };
    }
    previous = { pixels, portrait };
    return result;
  };
  return true;
})()

// Contract: invoke with Invoke-PreviewJS against the test desktop's own WebView,
// passing its preview canvas (bitmap dimensions are CSS size × DPR) and expected
// UI rotation (0/90/180/270) + mirror.
// Run only with synthetic fixtures/pattern1080.h264; this observer injects no UI
// and never returns or persists pixel data.
(() => {
  const colors = {
    red: [255, 0, 0], green: [0, 128, 0],
    blue: [0, 0, 255], yellow: [255, 255, 0],
  };
  const quadrants = [
    ["top-left", 0.25, 0.25], ["top-right", 0.75, 0.25],
    ["bottom-left", 0.25, 0.75], ["bottom-right", 0.75, 0.75],
  ];
  const classify = (rgb) => Object.entries(colors)
    .map(([name, target]) => ({
      name,
      error: Math.sqrt(rgb.reduce((sum, c, i) => sum + (c - target[i]) ** 2, 0)),
    }))
    .sort((a, b) => a.error - b.error);

  // Source quadrant at the inverse-mapped destination point. Mirror is applied
  // after rotation, as specified; pixel positions stay away from the PTS strip.
  const expectedColor = (x, y, rotation, mirror) => {
    if (mirror) x = 1 - x;
    let u, v;
    if (rotation === 0) [u, v] = [x, y];
    else if (rotation === 90) [u, v] = [y, 1 - x];
    else if (rotation === 180) [u, v] = [1 - x, 1 - y];
    else [u, v] = [1 - y, x];
    return (v < 0.5 ? (u < 0.5 ? "red" : "green")
      : (u < 0.5 ? "blue" : "yellow"));
  };

  window.__lcGoldenObserve = (canvas, expectedRotation, expectedMirror) => {
    if (![0, 90, 180, 270].includes(expectedRotation) ||
        typeof expectedMirror !== "boolean" || !canvas ||
        !Number.isInteger(canvas.width) || !Number.isInteger(canvas.height) ||
        canvas.width <= 0 || canvas.height <= 0)
      throw new TypeError("expected a positive-size preview canvas and explicit rotation/mirror");

    const unavailable = () => ({
      expected: { rotation: expectedRotation, mirror: expectedMirror },
      classification: [], metrics: {
        quadrantsPassed: 0, quadrantsTotal: 4, distinctColors: false,
        borders: [], pass: false, reason: "preview-not-drawn-or-unreadable",
      },
      comparison: {
        fixture: "fixtures/pattern1080.h264",
        reference: "independent quadrant geometry; red/green/blue/yellow source",
        toleranceRgbEuclidean: 115, borderToleranceRgbEuclidean: 65,
        note: "JPEG/YUV tolerance; validates sampled regions, not every pixel or PTS values",
      },
    });
    let ctx;
    try {
      ctx = canvas.getContext("2d", { willReadFrequently: true });
      if (!ctx) return unavailable();
      // Unpainted/cleared preview is commonly transparent black; do not fail polling.
    } catch {
      return unavailable();
    }
    const sample = (x, y) => {
      // Average 3x3 inside bitmap bounds to absorb JPEG/YUV quantization noise.
      const w = Math.min(3, canvas.width), h = Math.min(3, canvas.height);
      const px = Math.max(0, Math.min(canvas.width - w, Math.floor(x * canvas.width) - 1));
      const py = Math.max(0, Math.min(canvas.height - h, Math.floor(y * canvas.height) - 1));
      const data = ctx.getImageData(px, py, w, h).data;
      return [0, 1, 2].map((channel) => {
        let total = 0;
        for (let i = channel; i < data.length; i += 4) total += data[i];
        return total / (w * h);
      });
    };
    const wide = expectedRotation % 180 === 0;
    // Independently derived contain geometry: rotated 1080x1920 becomes
    // 607x1080 in 1920x1080, centered at x=656; half-scale preview is x=328..631.
    const region = wide
      ? { x: 0, y: 0, width: 960, height: 540 }
      : { x: 328, y: 0, width: 303, height: 540 };
    let results, interior, borderResults;
    try {
      results = quadrants.map(([position, fx, fy]) => {
        const x = (region.x + fx * region.width) / 960;
        const y = (region.y + fy * region.height) / 540;
        const ranked = classify(sample(x, y));
        const expected = expectedColor(fx, fy, expectedRotation, expectedMirror);
        const expectedError = ranked.find((c) => c.name === expected).error;
        return {
          region: position, expected, observed: ranked[0].name,
          colorError: Math.round(ranked[0].error),
          expectedError: Math.round(expectedError),
          pass: ranked[0].name === expected && expectedError <= 115,
        };
      });
      // Four-by-four interior grid catches misplaced boundaries, not just centers.
      interior = [0.125, 0.375, 0.625, 0.875].flatMap((fy) =>
        [0.125, 0.375, 0.625, 0.875].map((fx) => {
          const ranked = classify(sample(
            (region.x + fx * region.width) / 960,
            (region.y + fy * region.height) / 540,
          ));
          const expected = expectedColor(fx, fy, expectedRotation, expectedMirror);
          const expectedError = ranked.find((c) => c.name === expected).error;
          return { expected, observed: ranked[0].name,
            pass: ranked[0].name === expected && expectedError <= 115 };
        }));
      // Inverse compose mapping: at 90°, source x=dest y; at 270°, source x=1-dest y.
      // Keep this edge probe beyond x=W/2 to avoid the fixture's top PTS band.
      const y = wide ? 0.5 : expectedRotation === 90 ? 0.75 : 0.25;
      const edges = wide
        ? [{ edge: "left", x: 12 / 960, expected: "picture" },
          { edge: "right", x: 948 / 960, expected: "picture" }]
        : [
          { edge: "left-outside", x: (region.x - 8) / 960, expected: "letterbox" },
          { edge: "left-inside", x: (region.x + 8) / 960, expected: "picture" },
          { edge: "right-inside", x: (region.x + region.width - 8) / 960, expected: "picture" },
          { edge: "right-outside", x: (region.x + region.width + 8) / 960, expected: "letterbox" },
        ];
      borderResults = edges.map(({ edge, x, expected }) => {
        const [r, g, b] = sample(x, y);
        const blackError = Math.sqrt(r * r + g * g + b * b);
        return { edge, expected, blackError: Math.round(blackError),
          pass: expected === "picture" ? blackError > 100 : blackError <= 65 };
      });
    } catch {
      return unavailable();
    }
    const labels = results.map((r) => r.observed).join(",");
    const unique = new Set(labels.split(",")).size === 4;
    return {
      expected: { rotation: expectedRotation, mirror: expectedMirror },
      classification: results,
      metrics: {
        quadrantsPassed: results.filter((r) => r.pass).length,
        quadrantsTotal: 4, distinctColors: unique,
        interiorPassed: interior.filter((r) => r.pass).length,
        interiorTotal: interior.length,
        borders: borderResults,
        pass: results.every((r) => r.pass) && unique &&
          interior.every((r) => r.pass) && borderResults.every((r) => r.pass),
      },
      comparison: {
        fixture: "fixtures/pattern1080.h264",
        reference: "independent quadrant geometry; red/green/blue/yellow source",
        toleranceRgbEuclidean: 115,
        borderToleranceRgbEuclidean: 65,
        note: "JPEG/YUV RGB distance; 4x4 interior grid plus quadrant and edge samples, not every pixel or PTS values",
      },
    };
  };
})();

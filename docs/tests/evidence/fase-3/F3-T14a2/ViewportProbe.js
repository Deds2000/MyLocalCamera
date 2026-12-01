(async () => {
  const find = (testId) => document.querySelector(`[data-testid="${testId}"]`);
  const panel = find("panel");
  const side = find("side-panel");
  const list = find("side-panel-tabs");
  const content = find("active-tab-content");
  const viewport = content?.querySelector("[data-radix-scroll-area-viewport]");
  const camera = find("camera-tab");
  const preview = find("preview-frame");
  const hint = find("preview-usb-hint");
  const tabs = [...(list?.querySelectorAll('[role="tab"]') ?? [])];
  if (!panel || !side || !list || !content || !viewport || !camera || !preview || !hint) {
    return null;
  }

  const rect = (node) => node.getBoundingClientRect();
  const inside = (a, b) => a.left >= b.left - 1 && a.top >= b.top - 1 &&
    a.right <= b.right + 1 && a.bottom <= b.bottom + 1;
  const p = rect(panel);
  const l = rect(list);
  const c = rect(content);
  const v = rect(viewport);
  const tabRectsInsideList = tabs.every((tab) => {
    const bounds = rect(tab);
    return bounds.width > 0 && bounds.height > 0 && inside(bounds, l);
  });
  const tabLabelsFit = tabs.every((tab) => [...tab.children].every((child) =>
    inside(rect(child), rect(tab)) &&
    (child.tagName !== "SPAN" || child.scrollWidth <= child.clientWidth + 1)
  ));
  const startVisible = rect(camera).top >= v.top - 1;
  const maxScroll = Math.max(0, viewport.scrollHeight - viewport.clientHeight);
  const nextFrame = () => new Promise((resolve) => requestAnimationFrame(resolve));
  viewport.scrollTop = maxScroll;
  await nextFrame();
  const scrollReachedEnd = maxScroll <= 1 || viewport.scrollTop >= maxScroll - 1;
  const contentReachable = scrollReachedEnd && rect(camera).bottom <= v.bottom + 1;
  viewport.scrollTop = 0;
  await nextFrame();

  return {
    viewportWidth: innerWidth,
    viewportHeight: innerHeight,
    panelWidth: p.width,
    panelHook: Number(panel.dataset.panelWidth),
    compact: side.dataset.compact === "true",
    tabCount: tabs.length,
    tabNames: tabs.map((tab) => tab.getAttribute("aria-label")),
    tabText: tabs.map((tab) => tab.textContent.trim()),
    tabLabelsFit,
    previewHintFits: inside(rect(hint), rect(preview)),
    panelInsideViewport: inside(p, { left: 0, top: 0, right: innerWidth, bottom: innerHeight }),
    tabsInsidePanel: inside(l, p) && tabRectsInsideList,
    contentInsidePanel: inside(c, p),
    scrollViewportInsideContent: inside(v, c),
    startVisible,
    contentReachable,
    pageNoHorizontalOverflow: document.documentElement.scrollWidth <= innerWidth + 1,
    pageNoVerticalOverflow: document.documentElement.scrollHeight <= innerHeight + 1,
    panelNoHorizontalOverflow: side.scrollWidth <= side.clientWidth + 1,
    tabListNoHorizontalOverflow: list.scrollWidth <= list.clientWidth + 1,
    cameraSelected: tabs.some((tab) =>
      tab.dataset.testid === "tab-camera" && tab.getAttribute("aria-selected") === "true"
    )
  };
})()

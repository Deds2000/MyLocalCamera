import { copyFile, mkdir } from "node:fs/promises";
import { AxeBuilder } from "@axe-core/playwright";
import { expect, test, type Page } from "@playwright/test";
import { e2ePorts } from "../playwright.config";

const url = `http://127.0.0.1:${e2ePorts.desktop}/?catalog`;
const captureDir = "docs/ui/screens/desktop";

test.use({ locale: "pt-BR", reducedMotion: "reduce" });

async function openCatalog(page: Page) {
  await page.goto(url);
  await expect(page.getByTestId("catalog-desktop")).toBeVisible();
  await page.evaluate(() => document.fonts.ready.then(() => undefined));
}

test.beforeEach(async ({ page }, testInfo) => {
  test.skip(!testInfo.project.name.startsWith("desktop-"), "catálogo desktop");
  await openCatalog(page);
});

test("UT-3.26 — axe no catálogo desktop", async ({ page }) => {
  const { violations } = await new AxeBuilder({ page }).analyze();
  const serious = violations.filter(({ impact }) => impact === "serious" || impact === "critical");
  expect(serious.map(({ id, impact, nodes }) => ({
    id,
    impact,
    targets: nodes.map(({ target }) => target),
  }))).toEqual([]);
});

test("UT-3.27 — captura do catálogo sem overflow horizontal", async ({ page }, testInfo) => {
  const viewport = page.viewportSize();
  if (!viewport) throw new Error("Viewport desktop não configurada");
  const name = `catalog-${viewport.width}.png`;
  const widths = await page.evaluate(() => ({
    document: document.documentElement.scrollWidth,
    body: document.body.scrollWidth,
    viewport: document.documentElement.clientWidth,
  }));
  expect(widths.document).toBeLessThanOrEqual(widths.viewport + 1);
  expect(widths.body).toBeLessThanOrEqual(widths.viewport + 1);
  for (const id of ["catalog-long-pt-br", "catalog-pseudo"]) {
    const example = page.getByTestId(id);
    await expect(example).toBeVisible();
    const clipped = await example.evaluate((section) => {
      const walker = document.createTreeWalker(section, NodeFilter.SHOW_TEXT);
      let count = 0;
      for (let node = walker.nextNode(); node; node = walker.nextNode()) {
        if (!node.textContent?.trim() || node.parentElement?.closest(".sr-only, [hidden]")) continue;
        const range = document.createRange();
        range.selectNodeContents(node);
        for (const text of range.getClientRects()) {
          for (let parent = node.parentElement; parent; parent = parent.parentElement) {
            const style = getComputedStyle(parent);
            const bounds = parent.getBoundingClientRect();
            const clipsX = ["hidden", "clip"].includes(style.overflowX);
            const clipsY = ["hidden", "clip"].includes(style.overflowY);
            if ((clipsX && (text.left < bounds.left - 1 || text.right > bounds.right + 1)) ||
                (clipsY && (text.top < bounds.top - 1 || text.bottom > bounds.bottom + 1))) {
              count++;
              break;
            }
            if (parent === section) break;
          }
        }
      }
      return count;
    });
    expect(clipped, id).toBe(0);
  }
  await expect(page).toHaveScreenshot(name, { fullPage: true, animations: "disabled" });
  await mkdir(captureDir, { recursive: true });
  await copyFile(testInfo.snapshotPath(name), `${captureDir}/${name}`);
});

test("AT-3.12 — evita blur na prévia e deixa o catálogo estático com reduced motion", async ({ page }) => {
  const preview = page.getByTestId("catalog-preview-frame");
  await expect(preview.getByTestId("preview-frame").first()).toBeVisible();
  const layers = await page.getByTestId("catalog-desktop").evaluate((root) => {
    const previewRegion = root.querySelector('[data-testid="catalog-preview-frame"]');
    const blurred = [root, ...root.querySelectorAll("*")].flatMap((element) =>
      ["", "::before", "::after"]
        .filter((pseudo) => getComputedStyle(element, pseudo || null).backdropFilter.includes("blur("))
        .map(() => element)
    );
    return { catalog: blurred.length, preview: blurred.filter((el) => previewRegion?.contains(el)).length };
  });
  expect(layers.preview).toBe(0);
  expect(layers.catalog).toBeLessThanOrEqual(2);
  expect(await page.evaluate(() => matchMedia("(prefers-reduced-motion: reduce)").matches)).toBe(true);
  const animations = await page.getByTestId("catalog-desktop").evaluate((root) =>
    root.getAnimations({ subtree: true }).filter((animation) => animation.playState === "running").length
  );
  expect(animations).toBe(0);
});

test("AT-3.12 — opera abas e seleções com setas", async ({ page }, testInfo) => {
  test.skip(testInfo.project.name !== "desktop-1280x800", "uma passagem de teclado");
  const root = page.getByTestId("catalog-desktop");
  for (const [groupRole, itemRole, selected] of [
    ["tablist", "tab", "aria-selected"],
    ["radiogroup", "radio", "aria-checked"],
  ] as const) {
    const groups = await root.getByRole(groupRole).all();
    expect(groups.length).toBeGreaterThan(0);
    for (const group of groups) {
      const items = group.getByRole(itemRole, { disabled: false });
      if (await items.count() < 2) continue;
      await items.first().focus();
      const key = await group.getAttribute("aria-orientation") === "vertical" ? "ArrowDown" : "ArrowRight";
      await page.keyboard.press(key);
      await expect(items.nth(1)).toBeFocused();
      await page.keyboard.press("Space");
      await expect(items.nth(1)).toHaveAttribute(selected, "true");
    }
  }
});

test("AT-3.12 — exercita os estados interativos dos exemplos", async ({ page }, testInfo) => {
  test.skip(testInfo.project.name !== "desktop-1280x800", "uma passagem de estados");
  const trusted = page.getByTestId("catalog-trusted-examples");
  await expect(trusted.getByRole("listitem")).toHaveCount(1);
  await trusted.getByTestId("catalog-trusted-loading").click();
  await expect(trusted.getByRole("status")).toBeVisible();
  await trusted.getByTestId("catalog-trusted-error").click();
  await expect(trusted.getByRole("alert")).toBeVisible();
  await trusted.getByTestId("catalog-trusted-empty").click();
  await expect(trusted.getByText("Nenhum aparelho pareado.", { exact: true })).toBeVisible();

  await page.getByTestId("catalog-approval-error").click();
  const approval = page.getByTestId("approval-dialog");
  await expect(approval.getByRole("alert")).toBeVisible();
  await page.keyboard.press("Escape");
  await expect(approval).toBeHidden();
  await page.getByTestId("catalog-approval-busy").click();
  await expect(approval).toHaveAttribute("aria-busy", "true");
  await page.keyboard.press("Escape");
  await expect(approval).toBeHidden();

  await page.getByTestId("catalog-preview-overlay").click();
  await expect(page.getByTestId("catalog-preview-frame").getByTestId("preview-frame"))
    .toContainText("Sobreposição da prévia");

  await page.getByRole("tablist").getByRole("tab").nth(1).click();
  const toggles = page.getByTestId("catalog-toggle-group");
  const toggleItems = toggles.locator("button:enabled");
  await expect(toggleItems).toHaveCount(3);
  await toggleItems.nth(1).click();
  await expect(toggleItems.nth(1)).toHaveAttribute("data-state", "on");
  await expect(toggles.locator("button:disabled")).toHaveCount(1);

  const controls = page.getByTestId("catalog-desktop").locator("button:enabled:visible");
  const tooSmall = await controls.evaluateAll((buttons) => buttons.filter((button) => {
    const { width, height } = button.getBoundingClientRect();
    return width < 28 || height < 28;
  }).map((button) => button.getAttribute("data-testid") ?? button.getAttribute("aria-label") ?? button.textContent));
  expect(tooSmall).toEqual([]);

  for (const type of ["success", "error"]) {
    await page.getByTestId(`catalog-toast-${type}`).click();
    await expect(page.locator(`[data-sonner-toast][data-type="${type}"]`)).toBeVisible();
  }
});

test.describe("AT-3.12 — idioma inglês", () => {
  test.use({ locale: "en-US" });
  test("localiza os exemplos e preserva o texto de estresse em português", async ({ page }, testInfo) => {
    test.skip(testInfo.project.name !== "desktop-1280x800", "uma passagem em inglês");
    await expect(page.locator("html")).toHaveAttribute("lang", "en");
    await expect(page.getByRole("heading", { name: "Desktop component catalog" })).toBeVisible();
    const sample = (id: string) => page.getByTestId(id).locator("span.font-mono").textContent();
    const original = await sample("catalog-long-pt-br");
    const pseudo = await sample("catalog-pseudo");
    expect(original?.length ?? 0).toBeGreaterThan(0);
    expect(pseudo?.length ?? 0).toBeGreaterThanOrEqual(Math.ceil((original?.length ?? 0) * 1.4));
  });
});

test("AT-3.12 — tabula em ordem e mostra o foco", async ({ page }, testInfo) => {
  test.skip(testInfo.project.name !== "desktop-1280x800", "uma passagem de teclado");
  const root = page.getByTestId("catalog-desktop");
  const stopSelector = "a[href], button, input, select, textarea, [tabindex]";
  const expected = await root.evaluate((main, selector) => {
    const candidates = [...main.querySelectorAll<HTMLElement>(selector)];
    const stops = new Set<number>();
    for (const element of candidates) {
      if (element.tabIndex >= 0 && !element.matches(":disabled") && !element.closest("[inert], [hidden]") &&
          element.getClientRects().length && getComputedStyle(element).visibility === "visible") {
        // Radix delegates the tablist's sequential stop to its active tab.
        const stop = element.closest<HTMLElement>('[role="tablist"]') ?? element;
        stops.add(candidates.indexOf(stop));
      }
    }
    return [...stops];
  }, stopSelector);
  expect(expected.length).toBeGreaterThan(0);

  for (const index of expected) {
    await page.keyboard.press("Tab");
    const focus = await root.evaluate((main, selector) => {
      const active = document.activeElement;
      const candidates = [...main.querySelectorAll<HTMLElement>(selector)];
      if (!active) return null;
      const stop = active.closest<HTMLElement>('[role="tablist"]') ?? active as HTMLElement;
      const style = getComputedStyle(active);
      return {
        index: candidates.indexOf(stop),
        focusVisible: active.matches(":focus-visible") && !active.matches('[role="tablist"]'),
        indicator: style.boxShadow !== "none" ||
          (style.outlineStyle !== "none" && parseFloat(style.outlineWidth) > 0 &&
            style.outlineColor !== "rgba(0, 0, 0, 0)"),
      };
    }, stopSelector);
    expect(focus).toEqual({ index, focusVisible: true, indicator: true });
  }
});

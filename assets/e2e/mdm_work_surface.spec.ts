import {test, expect} from "@playwright/test"
import AxeBuilder from "@axe-core/playwright"
import {signIn} from "./support/sign_in"

/**
 * The steward review work surface (/app/mdm, ADR 0091) under axe, at desk
 * and phone widths. The surface must be clean of serious and critical
 * violations at both widths; the tab strip is the phone-width affordance,
 * and no column may clip at the desk width (the defect A2UI-16 recorded on
 * another host's board).
 *
 * Seed state: the tenant seeder provisions the demo tenant and its steward
 * queue data (the MDM why demo's seeder fills the same tenant), so this spec
 * runs against a queue with candidates in it. The Steward queue surface is
 * behind no flag; the reviewer audience covers the seeded steward account.
 */

const DESK = {width: 1440, height: 900}
const PHONE = {width: 390, height: 844}

const A2UI_TAGS = ["wcag2a", "wcag2aa", "wcag21aa", "best-practice"]

async function axe(page, tags: string[]) {
  const results = await new AxeBuilder({page}).withTags(tags).analyze()
  return results.violations
    .filter((violation) => violation.impact === "serious" || violation.impact === "critical")
    .map((violation) => ({id: violation.id, impact: violation.impact, nodes: violation.nodes.length}))
}

test.describe("steward work surface accessibility", () => {
  test.use({viewport: DESK})

  test("zero serious or critical violations at desk width, and no column clips", async ({page}) => {
    await signIn(page)
    await page.goto("/app/mdm")
    await expect(page.locator("ash-admin-data-grid")).toBeVisible({timeout: 30_000})

    const violations = await axe(page, A2UI_TAGS)
    expect(violations, `serious/critical violations: ${JSON.stringify(violations)}`).toEqual([])

    // No column clips at the right edge (A2UI-16's defect shape): the grid's
    // rendered width stays within the viewport.
    const clipped = await page.evaluate(() => {
      const deep = (root: ShadowRoot | Document, selector: string): Element | null => {
        const found = root.querySelector(selector)
        if (found) return found
        for (const node of root.querySelectorAll("*")) {
          const inner = node.shadowRoot && deep(node.shadowRoot, selector)
          if (inner) return inner
        }
        return null
      }
      const grid = deep(document, "ash-admin-data-grid")
      if (!grid) return true
      const box = grid.getBoundingClientRect()
      return box.right > window.innerWidth + 1 || box.left < -1
    })
    expect(clipped, "the grid clips outside the viewport at desk width").toBe(false)
  })

test.describe("steward work surface accessibility at phone width", () => {
  test.use({viewport: PHONE})

  test("zero serious or critical violations, tab strip visible", async ({page}) => {
    await signIn(page)
    await page.goto("/app/mdm")
    await expect(page.locator("ash-admin-data-grid")).toBeVisible({timeout: 30_000})

    const violations = await axe(page, A2UI_TAGS)
    expect(violations, `serious/critical violations: ${JSON.stringify(violations)}`).toEqual([])

    // The narrow container shows the layout's tab strip (ADR 0091).
    const tabs = await page.evaluate(() => {
      const deep = (root: ShadowRoot | Document, selector: string): Element | null => {
        const found = root.querySelector(selector)
        if (found) return found
        for (const node of root.querySelectorAll("*")) {
          const inner = node.shadowRoot && deep(node.shadowRoot, selector)
          if (inner) return inner
        }
        return null
      }
      const split = deep(document, "ash-admin-split-view")
      const root: ShadowRoot | Element | null = split ? (split.shadowRoot ?? split) : null
      const tablist = root?.querySelector("[role='tablist']")
      return tablist ? tablist.querySelectorAll("button[role='tab']").length : 0
    })
    expect(tabs, "the layout's tab strip is visible at phone width").toBe(3)
  })
})

})

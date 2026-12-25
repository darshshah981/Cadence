// Read locally generated fixtures only. Never open the rendered HTML or its links.
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { join } from "node:path"
import { pathToFileURL } from "node:url"

const modulePath = process.env.CADENCE_MARKED_MODULE
const { marked } = await import(modulePath ? pathToFileURL(modulePath).href : "marked")
const folder = process.argv[2]
for (const name of ["meeting", "history", "result", "inline", "long-meeting", "long-history"]) {
  const source = readFileSync(join(folder, name + ".md"), "utf8")
  const html = marked.parse(source, { async: false, gfm: true })
  assert.doesNotMatch(html, /<(?:a|img|iframe|script|object|svg)\b/i, name)
  assert.ok(html.includes("[draft](https://example.invalid/quote)"), name + " literal link")
  assert.ok(html.includes("![alternate](https://image.invalid/path)"), name + " literal image")
  assert.ok(html.includes("&lt;img src="), name + " literal HTML")
  assert.ok(html.includes("Zoe\u0308 🧑🏾‍💻 你好 مرحبا"), name + " exact Unicode")
  const headings = html.match(/<h1\b/g) || []
  assert.equal(headings.length, name === "inline" ? 0 : 1, name + " title")
  const blocks = html.match(/<pre><code\b/g) || []
  const expected = { meeting: 3, history: 2, result: 1, inline: 0, "long-meeting": 2, "long-history": 2 }
  assert.equal(blocks.length, expected[name], name + " literal blocks")
  console.log("Marked passed:", name, blocks.length, "blocks")
}

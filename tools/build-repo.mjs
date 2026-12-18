// Compiles every source in repo/sources into a single-file package, hashes it, and writes repo/index.json.
//   npm i typescript && node tools/build-repo.mjs
import fs from "node:fs";
import path from "node:path";
import crypto from "node:crypto";
import { createRequire } from "node:module";

const require = createRequire(import.meta.url);
const ts = require(process.env.TS_PATH || "typescript");
const root = path.resolve(path.dirname(new URL(import.meta.url).pathname), "..");
const sources = path.join(root, "repo", "sources");
const packages = path.join(root, "repo", "packages");
fs.mkdirSync(packages, { recursive: true });

const extensions = [];
for (const dir of fs.readdirSync(sources)) {
  const manifest = JSON.parse(fs.readFileSync(path.join(sources, dir, "manifest.json"), "utf8"));
  const tsSource = fs.readFileSync(path.join(sources, dir, "source.ts"), "utf8");
  const script = ts.transpileModule(tsSource, {
    compilerOptions: { target: ts.ScriptTarget.ES2019, module: ts.ModuleKind.None, removeComments: true },
  }).outputText;

  const file = `${manifest.id}-${manifest.version}.json`;
  const bytes = Buffer.from(JSON.stringify({ manifest, script }), "utf8");
  fs.writeFileSync(path.join(packages, file), bytes);
  extensions.push({
    id: manifest.id, name: manifest.name, lang: manifest.lang, version: manifest.version, kind: manifest.kind,
    types: manifest.types, permissions: manifest.permissions, domains: manifest.domains, author: manifest.author,
    package: `packages/${file}`, sha256: crypto.createHash("sha256").update(bytes).digest("hex"),
  });
  console.log(`built ${file} (${bytes.length} bytes)`);
}
fs.writeFileSync(path.join(root, "repo", "index.json"),
  JSON.stringify({ name: "Reader example repository", extensions }, null, 2) + "\n");
console.log("wrote repo/index.json");

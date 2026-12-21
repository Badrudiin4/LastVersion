#!/bin/sh
# Regenerates ReaderKit/Sources/ReaderRuntime/PaperbackCheerio.swift from cheerio (MIT).
set -e
tmp=$(mktemp -d); cd "$tmp"
npm init -y >/dev/null 2>&1
npm i cheerio@1.0.0-rc.12 esbuild --silent
printf 'import * as c from "cheerio/lib/slim";\n(typeof globalThis !== "undefined" ? globalThis : this).cheerio = { load: c.load };\n' > entry.js
npx esbuild entry.js --bundle --minify --format=iife --target=es2019 --platform=neutral --charset=ascii --main-fields=module,main --outfile=bundle.js
# Swift refuses raw control characters inside string literals: escape them
python3 -c "import re;s=open('bundle.js',encoding='utf-8').read();open('bundle.js','w').write(re.sub(r'[\\x00-\\x08\\x0b\\x0c\\x0e-\\x1f\\x7f-\\x9f]',lambda m:'\\\\x%02x'%ord(m.group()),s))"
out="$OLDPWD/ReaderKit/Sources/ReaderRuntime/PaperbackCheerio.swift"
{ printf 'import Foundation\n\n/// cheerio 1.0.0-rc.12 (MIT, "slim" build) as one script; exposes the global `cheerio`.\n/// Regenerate with tools/build-cheerio-bundle.sh.\nenum PaperbackCheerio {\n    static let script = ###"""\n'; cat bundle.js; printf '\n"""###\n}\n'; } > "$out"
echo "wrote $out"

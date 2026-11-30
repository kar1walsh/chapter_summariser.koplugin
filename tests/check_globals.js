// Report names a Lua file reads or writes as globals (i.e. not local in scope).
// Usage: node globals.js file.lua [...]
const lp = require("luaparse");
const fs = require("fs");
const STD = new Set(("string table math os io pcall xpcall type tostring tonumber ipairs pairs " +
  "require error select debug next setmetatable getmetatable unpack rawget rawset assert " +
  "G_reader_settings print collectgarbage dofile loadstring load package coroutine bit jit").split(" "));
let bad = 0;
for (const f of process.argv.slice(2)) {
  const code = fs.readFileSync(f, "utf8");
  const found = new Map();
  try {
    lp.parse(code, {
      luaVersion: "5.1", scope: true, locations: true,
      onCreateNode(n) {
        if (n.type === "Identifier" && n.isLocal === false && !STD.has(n.name)) {
          if (!found.has(n.name)) found.set(n.name, n.loc.start.line);
        }
      },
    });
  } catch (e) { console.log(f, "PARSE ERROR", e.message); bad++; continue; }
  // Method/field names (obj.name, obj:name) are Identifiers too; drop those.
  const ast = lp.parse(code, { luaVersion: "5.1", scope: true, locations: true });
  const fieldNames = new Set();
  (function walk(n) {
    if (!n || typeof n !== "object") return;
    if (n.type === "MemberExpression") fieldNames.add(n.identifier.loc.start.line + ":" + n.identifier.loc.start.column);
    if (n.type === "TableKeyString") fieldNames.add(n.key.loc.start.line + ":" + n.key.loc.start.column);
    for (const k in n) if (k !== "loc") { const v = n[k]; Array.isArray(v) ? v.forEach(walk) : walk(v); }
  })(ast);
  const real = [];
  (function walk(n) {
    if (!n || typeof n !== "object") return;
    if (n.type === "Identifier" && n.isLocal === false && !STD.has(n.name) &&
        !fieldNames.has(n.loc.start.line + ":" + n.loc.start.column)) real.push(n.name + "@" + n.loc.start.line);
    for (const k in n) if (k !== "loc") { const v = n[k]; Array.isArray(v) ? v.forEach(walk) : walk(v); }
  })(ast);
  const uniq = [...new Set(real.map(r => r.split("@")[0]))];
  if (uniq.length) { bad++; console.log(f, "GLOBALS:", uniq.map(u => real.find(r => r.startsWith(u + "@"))).join(", ")); }
  else console.log(f, "OK (no stray globals)");
}
process.exit(bad ? 1 : 0);

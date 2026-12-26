import { build } from "esbuild";
import { execFileSync } from "node:child_process";
import { cpSync, mkdirSync, readFileSync, rmSync } from "node:fs";

const OUT_DIR = "dist-tinycast";
const HELPER_APP = `${OUT_DIR}/assets/WifiHelper.app`;
const manifest = JSON.parse(readFileSync("package.json", "utf8"));

rmSync(OUT_DIR, { recursive: true, force: true });
mkdirSync(OUT_DIR, { recursive: true });

await build({
  entryPoints: manifest.commands.map((command) => ({
    in: `src/${command.name}.tsx`,
    out: command.name,
  })),
  outdir: OUT_DIR,
  bundle: true,
  format: "cjs",
  platform: "node",
  target: "es2020",
  jsx: "automatic",
  external: ["@raycast/api", "react", "react/jsx-runtime"],
});

cpSync("package.json", `${OUT_DIR}/package.json`);
cpSync("assets", `${OUT_DIR}/assets`, { recursive: true });

mkdirSync(`${HELPER_APP}/Contents/MacOS`, { recursive: true });
cpSync("helper/Info.plist", `${HELPER_APP}/Contents/Info.plist`);
execFileSync(
  "/usr/bin/swiftc",
  ["-O", "-swift-version", "5", "helper/main.swift", "-o", `${HELPER_APP}/Contents/MacOS/WifiHelper`],
  { stdio: "inherit" },
);
execFileSync("/usr/bin/codesign", ["--force", "--sign", "-", HELPER_APP], { stdio: "inherit" });

console.log(`Built ${manifest.commands.length} command(s) into ${OUT_DIR}/`);

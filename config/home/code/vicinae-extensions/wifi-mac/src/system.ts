import { environment } from "@raycast/api";
import { execFile } from "child_process";
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "fs";
import { networkInterfaces, tmpdir } from "os";
import { join } from "path";
import { promisify } from "util";

const execFileAsync = promisify(execFile);

export interface Network {
  ssid: string;
  bssid?: string;
  rssi: number;
  channel: number;
  band: string;
  security: string;
  known: boolean;
  current: boolean;
}

export interface WifiState {
  device: string;
  power: boolean;
  rate?: number;
  networks?: Network[];
}

export interface Traffic {
  received: number;
  sent: number;
}

export interface SpeedResult {
  download: number;
  upload: number;
  latency?: number;
}

export type HelperRequest =
  | { action: "scan" | "disconnect" | "power-on" | "power-off" }
  | { action: "connect"; ssid: string; password?: string };

export class WifiError extends Error {
  constructor(
    readonly code: string,
    message: string,
  ) {
    super(message);
  }
}

// `open` makes the helper its own app in the eyes of macOS. Spawned directly, it
// would be judged by Tinycast's location access, which Tinycast never asks for.
export async function callHelper(request: HelperRequest): Promise<WifiState> {
  const directory = mkdtempSync(join(tmpdir(), "wifi-manager-"));
  const requestPath = join(directory, "request.json");
  const responsePath = join(directory, "response.json");
  try {
    writeFileSync(requestPath, JSON.stringify(request));
    await execFileAsync(
      "/usr/bin/open",
      ["-g", "-n", "-W", "-a", join(environment.assetsPath, "WifiHelper.app"), "--args", requestPath, responsePath],
      { timeout: 90000 },
    );
    const { ok, code, error, ...state } = JSON.parse(readFileSync(responsePath, "utf8"));
    if (!ok) throw new WifiError(code, error);
    return state;
  } finally {
    rmSync(directory, { recursive: true, force: true });
  }
}

export async function forgetNetwork(device: string, ssid: string): Promise<void> {
  const { stdout } = await execFileAsync("/usr/sbin/networksetup", ["-removepreferredwirelessnetwork", device, ssid]);
  if (!stdout.startsWith("Removed")) throw new Error(stdout.trim());
}

export function ipAddress(device: string): string | undefined {
  return networkInterfaces()[device]?.find((address) => address.family === "IPv4")?.address;
}

export async function readTraffic(device: string): Promise<Traffic> {
  const { stdout } = await execFileAsync("/usr/sbin/netstat", ["-ibn", "-I", device]);
  const columns = (stdout.split("\n").find((line) => line.includes("<Link#")) ?? "").trim().split(/\s+/);
  return { received: Number(columns.at(-5)) || 0, sent: Number(columns.at(-2)) || 0 };
}

export async function testSpeed(device: string): Promise<SpeedResult> {
  const { stdout } = await execFileAsync("/usr/bin/networkQuality", ["-c", "-I", device], { timeout: 60000 });
  const result = JSON.parse(stdout);
  if (!result.dl_throughput) throw new Error("No internet connection");
  return {
    download: result.dl_throughput / 1e6,
    upload: result.ul_throughput / 1e6,
    latency: result.base_rtt,
  };
}

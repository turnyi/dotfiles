import {
  Action,
  ActionPanel,
  Alert,
  Color,
  Icon,
  List,
  Toast,
  confirmAlert,
  open,
  showToast,
  useNavigation,
} from "@raycast/api";
import { useCallback, useEffect, useState } from "react";
import { ConnectForm } from "./connect-form";
import {
  Network,
  SpeedResult,
  Traffic,
  WifiError,
  WifiState,
  callHelper,
  forgetNetwork,
  ipAddress,
  readTraffic,
  testSpeed,
} from "./system";

const TRAFFIC_INTERVAL_MS = 2000;
const LOCATION_SETTINGS = "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices";
const WIFI_SETTINGS = "x-apple.systempreferences:com.apple.wifi-settings-extension";

function signalPercent(rssi: number): number {
  return Math.max(0, Math.min(100, 2 * (rssi + 100)));
}

function signalIcon(percent: number) {
  if (percent >= 75) return { source: Icon.FullSignal, tintColor: Color.Green };
  if (percent >= 50) return { source: Icon.Signal3, tintColor: Color.Green };
  if (percent >= 25) return { source: Icon.Signal2, tintColor: Color.Orange };
  return { source: Icon.Signal1, tintColor: Color.Red };
}

function formatRate(bytesPerSecond: number): string {
  if (bytesPerSecond >= 1e6) return `${(bytesPerSecond / 1e6).toFixed(1)} MB/s`;
  return `${Math.round(bytesPerSecond / 1e3)} KB/s`;
}

function errorMessage(error: unknown): string {
  return error instanceof Error ? error.message : String(error);
}

function useTraffic(device?: string): Traffic | undefined {
  const [rate, setRate] = useState<Traffic>();

  useEffect(() => {
    if (!device) return;
    let active = true;
    let previous: (Traffic & { at: number }) | undefined;

    async function sample(name: string) {
      const total = { ...(await readTraffic(name)), at: Date.now() };
      if (!active) return;
      if (previous && total.at > previous.at) {
        const seconds = (total.at - previous.at) / 1000;
        setRate({
          received: Math.max(0, total.received - previous.received) / seconds,
          sent: Math.max(0, total.sent - previous.sent) / seconds,
        });
      }
      previous = total;
    }

    const tick = () => sample(device).catch(() => undefined);
    tick();
    const timer = setInterval(tick, TRAFFIC_INTERVAL_MS);
    return () => {
      active = false;
      clearInterval(timer);
      setRate(undefined);
    };
  }, [device]);

  return rate;
}

export default function Command() {
  const { push } = useNavigation();
  const [state, setState] = useState<WifiState>();
  const [error, setError] = useState<WifiError>();
  const [loading, setLoading] = useState(true);
  const [speed, setSpeed] = useState<SpeedResult>();

  const networks = state?.networks ?? [];
  const current = networks.find((network) => network.current);
  const traffic = useTraffic(current && state?.device);

  const refresh = useCallback(async () => {
    setLoading(true);
    try {
      setState(await callHelper({ action: "scan" }));
      setError(undefined);
    } catch (err) {
      setError(err instanceof WifiError ? err : new WifiError("failed", errorMessage(err)));
    } finally {
      setLoading(false);
    }
  }, []);

  useEffect(() => {
    refresh();
  }, [refresh]);

  async function run(title: string, done: string, task: () => Promise<unknown>) {
    const toast = await showToast({ style: Toast.Style.Animated, title });
    try {
      await task();
      toast.style = Toast.Style.Success;
      toast.title = done;
    } catch (err) {
      toast.style = Toast.Style.Failure;
      toast.title = "Something went wrong";
      toast.message = errorMessage(err);
    }
  }

  async function connect(ssid: string, password?: string): Promise<boolean> {
    const toast = await showToast({ style: Toast.Style.Animated, title: `Connecting to ${ssid}…` });
    try {
      await callHelper({ action: "connect", ssid, password });
      toast.style = Toast.Style.Success;
      toast.title = `Connected to ${ssid}`;
      setSpeed(undefined);
      refresh();
      return true;
    } catch (err) {
      toast.style = Toast.Style.Failure;
      toast.title = `Couldn't connect to ${ssid}`;
      toast.message = errorMessage(err);
      if (!password && err instanceof WifiError && err.code === "password") {
        push(<ConnectForm ssid={ssid} onConnect={connect} />);
      }
      return false;
    }
  }

  function select(network: Network) {
    if (network.security.includes("Enterprise") && !network.known) return open(WIFI_SETTINGS);
    if (network.known || network.security === "Open") return connect(network.ssid);
    push(<ConnectForm ssid={network.ssid} onConnect={connect} />);
  }

  const disconnect = () =>
    run("Disconnecting…", "Disconnected", async () => {
      await callHelper({ action: "disconnect" });
      setSpeed(undefined);
      await refresh();
    });

  const setPower = (on: boolean) =>
    run(`Turning Wi-Fi ${on ? "on" : "off"}…`, `Wi-Fi is ${on ? "on" : "off"}`, async () => {
      await callHelper({ action: on ? "power-on" : "power-off" });
      await refresh();
    });

  const measure = (device: string) =>
    run("Testing speed, about 20 seconds…", "Speed test finished", async () => setSpeed(await testSpeed(device)));

  async function forget(device: string, ssid: string) {
    const confirmed = await confirmAlert({
      title: `Forget ${ssid}?`,
      message: "You'll need its password to join again.",
      primaryAction: { title: "Forget", style: Alert.ActionStyle.Destructive },
    });
    if (!confirmed) return;
    await run(`Forgetting ${ssid}…`, `Forgot ${ssid}`, async () => {
      await forgetNetwork(device, ssid);
      await refresh();
    });
  }

  const generalActions = (
    <ActionPanel.Section>
      <Action
        title="Scan Again"
        icon={Icon.ArrowClockwise}
        shortcut={{ modifiers: ["cmd"], key: "r" }}
        onAction={refresh}
      />
      <Action
        title="Join Other Network…"
        icon={Icon.Plus}
        shortcut={{ modifiers: ["cmd"], key: "n" }}
        onAction={() => push(<ConnectForm onConnect={connect} />)}
      />
      <Action
        title="Turn Wi-Fi Off"
        icon={Icon.WifiDisabled}
        shortcut={{ modifiers: ["cmd", "shift"], key: "o" }}
        onAction={() => setPower(false)}
      />
      <Action title="Open Wi-Fi Settings" icon={Icon.Gear} onAction={() => open(WIFI_SETTINGS)} />
    </ActionPanel.Section>
  );

  function renderNetwork(network: Network, device: string) {
    const percent = signalPercent(network.rssi);
    const ip = network.current ? ipAddress(device) : undefined;
    const { Label, Separator } = List.Item.Detail.Metadata;

    return (
      <List.Item
        key={network.ssid}
        title={network.ssid}
        icon={network.current ? { source: Icon.CheckCircle, tintColor: Color.Green } : signalIcon(percent)}
        accessories={[
          ...(network.known && !network.current ? [{ icon: Icon.Star, tooltip: "Saved" }] : []),
          ...(network.security === "Open" ? [] : [{ icon: Icon.Lock, tooltip: network.security }]),
          { text: `${percent}%` },
        ]}
        detail={
          <List.Item.Detail
            metadata={
              <List.Item.Detail.Metadata>
                {network.current && (
                  <>
                    <Label title="Status" text="Connected" />
                    {ip && <Label title="IP Address" text={ip} />}
                    {!!state?.rate && <Label title="Link Rate" text={`${Math.round(state.rate)} Mbps`} />}
                    <Label title="Downloading Now" text={traffic ? formatRate(traffic.received) : "…"} />
                    <Label title="Uploading Now" text={traffic ? formatRate(traffic.sent) : "…"} />
                    <Separator />
                    <Label title="Speed Test" text={speed ? "" : "Press ⌘T to run"} />
                    {speed && <Label title="Download" text={`${speed.download.toFixed(1)} Mbps`} />}
                    {speed && <Label title="Upload" text={`${speed.upload.toFixed(1)} Mbps`} />}
                    {speed?.latency && <Label title="Latency" text={`${Math.round(speed.latency)} ms`} />}
                    <Separator />
                  </>
                )}
                <Label title="Signal" text={`${percent}% (${network.rssi} dBm)`} />
                <Label title="Band" text={`${network.band}, channel ${network.channel}`} />
                <Label title="Security" text={network.security} />
                <Label title="Saved" text={network.known ? "Yes" : "No"} />
              </List.Item.Detail.Metadata>
            }
          />
        }
        actions={
          <ActionPanel>
            <ActionPanel.Section>
              {network.current ? (
                <Action title="Disconnect" icon={Icon.XMarkCircle} onAction={disconnect} />
              ) : (
                <Action title="Connect" icon={Icon.Wifi} onAction={() => select(network)} />
              )}
              {current && (
                <Action
                  title="Test Speed"
                  icon={Icon.Gauge}
                  shortcut={{ modifiers: ["cmd"], key: "t" }}
                  onAction={() => measure(device)}
                />
              )}
              {ip && <Action.CopyToClipboard title="Copy IP Address" content={ip} />}
              {network.known && (
                <Action
                  title="Forget Network"
                  icon={Icon.Trash}
                  style={Action.Style.Destructive}
                  shortcut={{ modifiers: ["ctrl"], key: "x" }}
                  onAction={() => forget(device, network.ssid)}
                />
              )}
            </ActionPanel.Section>
            {generalActions}
          </ActionPanel>
        }
      />
    );
  }

  if (error) {
    const needsLocation = error.code === "location";
    return (
      <List>
        <List.EmptyView
          icon={Icon.WifiDisabled}
          title={needsLocation ? "Allow location access to see networks" : "Couldn't scan for networks"}
          description={
            needsLocation
              ? "macOS hides network names without it. Turn on Wi-Fi Manager in Location Services, then try again."
              : error.message
          }
          actions={
            <ActionPanel>
              {needsLocation && (
                <Action title="Open Location Settings" icon={Icon.Gear} onAction={() => open(LOCATION_SETTINGS)} />
              )}
              <Action title="Try Again" icon={Icon.ArrowClockwise} onAction={refresh} />
            </ActionPanel>
          }
        />
      </List>
    );
  }

  if (state && !state.power) {
    return (
      <List isLoading={loading}>
        <List.EmptyView
          icon={Icon.WifiDisabled}
          title="Wi-Fi is off"
          actions={
            <ActionPanel>
              <Action title="Turn Wi-Fi On" icon={Icon.Wifi} onAction={() => setPower(true)} />
            </ActionPanel>
          }
        />
      </List>
    );
  }

  const saved = networks.filter((network) => network.known && !network.current);
  const others = networks.filter((network) => !network.known && !network.current);

  return (
    <List isLoading={loading} isShowingDetail={networks.length > 0} searchBarPlaceholder="Search networks">
      <List.EmptyView
        icon={Icon.Wifi}
        title={loading ? "Looking for networks…" : "No networks found"}
        actions={<ActionPanel>{generalActions}</ActionPanel>}
      />
      {state && current && <List.Section title="Connected">{renderNetwork(current, state.device)}</List.Section>}
      {state && (
        <List.Section title="Saved">{saved.map((network) => renderNetwork(network, state.device))}</List.Section>
      )}
      {state && (
        <List.Section title="Other Networks">
          {others.map((network) => renderNetwork(network, state.device))}
        </List.Section>
      )}
    </List>
  );
}

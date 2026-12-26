import AppKit
import CoreLocation
import CoreWLAN

struct Request: Decodable {
  let action: String
  let ssid: String?
  let password: String?
}

struct Network: Encodable {
  let ssid: String
  let bssid: String?
  let rssi: Int
  let channel: Int
  let band: String
  let security: String
  let known: Bool
  let current: Bool
}

struct Response: Encodable {
  var ok = true
  var code: String?
  var error: String?
  var device: String?
  var power: Bool?
  var rate: Double?
  var networks: [Network]?
}

struct HelperError: Error {
  let code: String
  let message: String
}

func bandName(_ channel: CWChannel?) -> String {
  switch channel?.channelBand {
  case .band2GHz: return "2.4 GHz"
  case .band5GHz: return "5 GHz"
  case .band6GHz: return "6 GHz"
  default: return "Unknown band"
  }
}

let securityNames: [(CWSecurity, String)] = [
  (.wpa3Enterprise, "WPA3 Enterprise"),
  (.wpa2Enterprise, "WPA2 Enterprise"),
  (.wpaEnterpriseMixed, "WPA Enterprise"),
  (.wpaEnterprise, "WPA Enterprise"),
  (.enterprise, "Enterprise"),
  (.wpa3Transition, "WPA2/WPA3"),
  (.wpa3Personal, "WPA3"),
  (.wpa2Personal, "WPA2"),
  (.wpaPersonalMixed, "WPA/WPA2"),
  (.wpaPersonal, "WPA"),
  (.personal, "WPA"),
  (.dynamicWEP, "WEP"),
  (.WEP, "WEP"),
  (.oweTransition, "Open"),
  (.OWE, "Open"),
  (.none, "Open"),
]

func securityName(_ network: CWNetwork) -> String {
  securityNames.first { network.supportsSecurity($0.0) }?.1 ?? "Unknown"
}

func securityName(_ security: CWSecurity) -> String {
  securityNames.first { $0.0 == security }?.1 ?? "Unknown"
}

func knownSsids(_ interface: CWInterface) -> Set<String> {
  let profiles = interface.configuration()?.networkProfiles.array as? [CWNetworkProfile] ?? []
  return Set(profiles.compactMap(\.ssid))
}

func scan(_ interface: CWInterface) throws -> [Network] {
  let known = knownSsids(interface)
  let currentSsid = interface.ssid()
  let currentBssid = interface.bssid()
  let found: Set<CWNetwork>
  do {
    found = try interface.scanForNetworks(withSSID: nil)
  } catch {
    guard let cached = interface.cachedScanResults(), !cached.isEmpty else { throw error }
    found = cached
  }

  var strongest: [String: Network] = [:]
  for network in found {
    guard let ssid = network.ssid, !ssid.isEmpty, ssid != currentSsid else { continue }
    if let existing = strongest[ssid], existing.rssi >= network.rssiValue { continue }
    strongest[ssid] = Network(
      ssid: ssid, bssid: network.bssid, rssi: network.rssiValue,
      channel: network.wlanChannel?.channelNumber ?? 0, band: bandName(network.wlanChannel),
      security: securityName(network), known: known.contains(ssid), current: false)
  }

  var networks = strongest.values.sorted { $0.rssi > $1.rssi }
  if let currentSsid {
    let channel = interface.wlanChannel()
    networks.insert(
      Network(
        ssid: currentSsid, bssid: currentBssid, rssi: interface.rssiValue(),
        channel: channel?.channelNumber ?? 0, band: bandName(channel),
        security: securityName(interface.security()), known: known.contains(currentSsid),
        current: true),
      at: 0)
  }
  return networks
}

func networksetup(_ arguments: [String]) throws -> String {
  let process = Process()
  let output = Pipe()
  process.executableURL = URL(fileURLWithPath: "/usr/sbin/networksetup")
  process.arguments = arguments
  process.standardOutput = output
  process.standardError = output
  try process.run()
  let data = output.fileHandleForReading.readDataToEndOfFile()
  process.waitUntilExit()
  return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
}

func waitForConnection(_ interface: CWInterface, to ssid: String) -> Bool {
  for _ in 0..<20 {
    if interface.ssid() == ssid { return true }
    Thread.sleep(forTimeInterval: 0.5)
  }
  return false
}

func savedPassword(_ ssid: Data) -> String? {
  var password: NSString?
  let status = CWKeychainFindWiFiPassword(.user, ssid, &password)
  return status == errSecSuccess ? password as String? : nil
}

func remember(_ ssid: String, _ ssidData: Data, _ password: String?, _ network: CWNetwork, _ interface: CWInterface) {
  if let password { _ = CWKeychainSetWiFiPassword(.user, ssidData, password) }
  guard !knownSsids(interface).contains(ssid), let device = interface.interfaceName else { return }
  let type =
    network.supportsSecurity(.wpa3Personal) && !network.supportsSecurity(.wpa2Personal) ? "WPA3"
    : password == nil ? "OPEN" : "WPA2"
  _ = try? networksetup(["-addpreferredwirelessnetworkatindex", device, ssid, "0", type])
}

func connect(_ interface: CWInterface, ssid: String, password: String?) throws {
  let matches = try interface.scanForNetworks(withName: ssid, includeHidden: true)
  guard let network = matches.max(by: { $0.rssiValue < $1.rssiValue }) else {
    throw HelperError(code: "not-found", message: "\(ssid) is out of range")
  }
  let security = securityName(network)
  if security.contains("Enterprise") {
    throw HelperError(code: "enterprise", message: "Join enterprise networks from System Settings")
  }

  let ssidData = network.ssidData ?? Data(ssid.utf8)
  let isOpen = security == "Open"
  let secret = isOpen ? nil : password ?? savedPassword(ssidData)

  if isOpen || secret != nil {
    do {
      try interface.associate(to: network, password: secret)
    } catch {
      let code = isOpen ? "failed" : "password"
      throw HelperError(code: code, message: error.localizedDescription)
    }
  } else if knownSsids(interface).contains(ssid), let device = interface.interfaceName {
    // networksetup exits 0 even when joining fails, so waitForConnection decides.
    _ = try networksetup(["-setairportnetwork", device, ssid])
  } else {
    throw HelperError(code: "password", message: "\(ssid) needs a password")
  }

  guard waitForConnection(interface, to: ssid) else {
    throw HelperError(code: isOpen ? "failed" : "password", message: "Couldn't join \(ssid)")
  }
  remember(ssid, ssidData, secret, network, interface)
}

func handle(_ request: Request) throws -> Response {
  guard let interface = CWWiFiClient.shared().interface() else {
    throw HelperError(code: "no-interface", message: "This Mac has no Wi-Fi interface")
  }
  var response = Response(device: interface.interfaceName, power: interface.powerOn())
  switch request.action {
  case "scan":
    if interface.powerOn() {
      response.networks = try scan(interface)
      response.rate = interface.transmitRate()
    }
  case "connect":
    guard let ssid = request.ssid else {
      throw HelperError(code: "invalid", message: "No network name given")
    }
    try connect(interface, ssid: ssid, password: request.password)
  case "disconnect":
    interface.disassociate()
  case "power-on", "power-off":
    try interface.setPower(request.action == "power-on")
  default:
    throw HelperError(code: "invalid", message: "Unknown action \(request.action)")
  }
  return response
}

final class Delegate: NSObject, NSApplicationDelegate, CLLocationManagerDelegate {
  let request: Request
  let responsePath: String
  let location = CLLocationManager()
  var started = false

  init(request: Request, responsePath: String) {
    self.request = request
    self.responsePath = responsePath
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    guard ["scan", "connect"].contains(request.action) else { return start() }
    location.delegate = self
    checkAuthorization()
    DispatchQueue.main.asyncAfter(deadline: .now() + 60) { [self] in
      if !started { denied() }
    }
  }

  func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
    checkAuthorization()
  }

  func checkAuthorization() {
    switch location.authorizationStatus {
    case .notDetermined:
      NSApp.activate(ignoringOtherApps: true)
      location.requestWhenInUseAuthorization()
      location.startUpdatingLocation()
    case .denied, .restricted: denied()
    default: start()
    }
  }

  func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {}

  func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}

  func denied() {
    finish(Response(ok: false, code: "location", error: "Location access is off for Wi-Fi Manager"))
  }

  func start() {
    guard !started else { return }
    started = true
    location.stopUpdatingLocation()
    DispatchQueue.global().async { [self] in
      do {
        finish(try handle(request))
      } catch let error as HelperError {
        finish(Response(ok: false, code: error.code, error: error.message))
      } catch {
        finish(Response(ok: false, code: "failed", error: error.localizedDescription))
      }
    }
  }

  func finish(_ response: Response) {
    let data = try? JSONEncoder().encode(response)
    FileManager.default.createFile(atPath: responsePath, contents: data, attributes: [.posixPermissions: 0o600])
    exit(0)
  }
}

let arguments = CommandLine.arguments
guard arguments.count == 3, let data = FileManager.default.contents(atPath: arguments[1]) else { exit(64) }
try? FileManager.default.removeItem(atPath: arguments[1])
guard let request = try? JSONDecoder().decode(Request.self, from: data) else { exit(65) }

let app = NSApplication.shared
let delegate = Delegate(request: request, responsePath: arguments[2])
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()

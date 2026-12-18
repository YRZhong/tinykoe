import Foundation

enum DeviceRegistry {
    static let aid: UInt32 = 401734
    static let asrAppKey = "OrnqKvSSrs"
    static let appVersionCode = "100307013"
    static let appVersionName = "1.3.7"
    static let userAgent = "com.bytedance.android.doubaoime/100307013 (Linux; U; Android 16; en_US; Pixel 7 Pro; Build/BP2A.250605.031.A2; Cronet/TTNetVersion:94cf429a 2025-11-17 QuicVersion:1f89f732 2025-05-08)"
    private static let registerURL = "https://log-klink.zijieapi.com/service/2/device_register/"
    private static let defaultsKey = "doubaoIMEDeviceID"

    static var cachedDeviceID: String? {
        guard let id = UserDefaults.standard.string(forKey: defaultsKey), !id.isEmpty else {
            return nil
        }
        return id
    }

    static func ensureDeviceID() async throws -> String {
        if let existing = cachedDeviceID {
            return existing
        }
        let deviceID = try await register()
        UserDefaults.standard.set(deviceID, forKey: defaultsKey)
        Log.asr.info("DoubaoIME device registered")
        return deviceID
    }

    private static func randomHex(bytes count: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: count)
        _ = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    private static func register() async throws -> String {
        let cdid = UUID().uuidString.lowercased()
        let openudid = randomHex(bytes: 8)
        let clientudid = UUID().uuidString.lowercased()
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)

        var components = URLComponents(string: registerURL)!
        components.queryItems = [
            URLQueryItem(name: "device_platform", value: "android"),
            URLQueryItem(name: "os", value: "android"),
            URLQueryItem(name: "ssmix", value: "a"),
            URLQueryItem(name: "_rticket", value: "\(nowMs)"),
            URLQueryItem(name: "cdid", value: cdid),
            URLQueryItem(name: "channel", value: "official"),
            URLQueryItem(name: "aid", value: "\(aid)"),
            URLQueryItem(name: "app_name", value: "oime"),
            URLQueryItem(name: "version_code", value: appVersionCode),
            URLQueryItem(name: "version_name", value: appVersionName),
            URLQueryItem(name: "manifest_version_code", value: appVersionCode),
            URLQueryItem(name: "update_version_code", value: appVersionCode),
            URLQueryItem(name: "resolution", value: "1080*2400"),
            URLQueryItem(name: "dpi", value: "420"),
            URLQueryItem(name: "device_type", value: "Pixel 7 Pro"),
            URLQueryItem(name: "device_brand", value: "google"),
            URLQueryItem(name: "language", value: "zh"),
            URLQueryItem(name: "os_api", value: "34"),
            URLQueryItem(name: "os_version", value: "16"),
            URLQueryItem(name: "ac", value: "wifi"),
        ]

        guard let url = components.url else {
            throw ASRError.connection("Invalid device register URL")
        }

        let body: [String: Any] = [
            "magic_tag": "ss_app_log",
            "header": [
                "device_id": 0,
                "install_id": 0,
                "aid": aid,
                "app_name": "oime",
                "version_code": 100307013,
                "version_name": appVersionName,
                "manifest_version_code": 100307013,
                "update_version_code": 100307013,
                "channel": "official",
                "package": "com.bytedance.android.doubaoime",
                "device_platform": "android",
                "os": "android",
                "os_api": "34",
                "os_version": "16",
                "device_type": "Pixel 7 Pro",
                "device_brand": "google",
                "device_model": "Pixel 7 Pro",
                "resolution": "1080*2400",
                "dpi": "420",
                "language": "zh",
                "timezone": 8,
                "access": "wifi",
                "rom": "UP1A.231005.007",
                "rom_version": "UP1A.231005.007",
                "region": "CN",
                "tz_name": "Asia/Shanghai",
                "tz_offset": 28800,
                "sim_region": "cn",
                "carrier_region": "cn",
                "cpu_abi": "arm64-v8a",
                "build_serial": "unknown",
                "not_request_sender": 0,
                "sig_hash": "",
                "google_aid": "",
                "mc": "",
                "serial_number": "",
                "openudid": openudid,
                "clientudid": clientudid,
                "cdid": cdid,
            ],
            "_gen_time": nowMs,
        ]

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 10
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
            throw ASRError.connection("Device registration HTTP \(code)")
        }

        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ASRError.connection("Device registration returned invalid JSON")
        }

        if let num = json["device_id"] as? NSNumber, num.uint64Value != 0 {
            return num.stringValue
        }
        if let str = json["device_id_str"] as? String, !str.isEmpty, str != "0" {
            return str
        }
        throw ASRError.connection("Device registration missing device_id")
    }
}

import Foundation

enum DeviceHosts {
    static let laundryAPI = decode("dXNlcmFwaS5xaWVrai5jb20=")
    static let laundryWeb = decode("aDUucWlla2ouY29t")
    static let washerAPI = decode("cGhvZW5peC51amluZy5vbmxpbmU=")
    static let washerLink = decode("YXBwLmxpdHRsZXN3YW4uY29t")
    static let washerCode = decode("cS51amluZy5jb20uY24=")
    static let walletAuthorization = decode("b3BlbmF1dGguYWxpcGF5LmNvbQ==")
    static let washerCallback = decode("d3guemhpbmVuZ3hpeWlmYW5nLmNu")
    static let utilityLink = decode("aS5obmt6eS5jb20=")
    static let utilityAPI = OctUtil.apiHost
    static let washerType = decode("VWppbmc=")
    static let laundryScheme = decode("cWlla2o=")
    static let utilityAgent = decode("QW5kcm9pZF9pbGlmZTc5OF8zLjEuMTI=")

    private static func decode(_ value: String) -> String {
        String(decoding: Data(base64Encoded: value)!, as: UTF8.self)
    }
}

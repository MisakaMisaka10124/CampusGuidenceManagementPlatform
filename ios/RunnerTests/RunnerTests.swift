import Foundation
import Testing

/// 宿主为 Runner.app，Bundle.main 即应用本身：扫码与相册用到的权限说明缺失会导致系统直接终止应用。
struct RunnerTests {

  @Test func cameraAndPhotoUsageDescriptionsPresent() {
    for key in ["NSCameraUsageDescription", "NSPhotoLibraryUsageDescription", "NSLocalNetworkUsageDescription"] {
      let value = Bundle.main.object(forInfoDictionaryKey: key) as? String
      #expect(value?.isEmpty == false, "Info.plist 缺少 \(key)")
    }
  }

  @Test func campusEnvironmentIsKnown() {
    let env = Bundle.main.object(forInfoDictionaryKey: "CampusEnv") as? String
    #expect(["dev", "staging", "prod"].contains(env ?? ""), "CampusEnv 应由 xcconfig 注入")
  }

}

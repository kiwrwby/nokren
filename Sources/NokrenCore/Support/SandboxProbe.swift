import IOSurface

public enum SandboxProbe {
    /// Codex's workspace-write profile denies `IOSurfaceRootUserClient`; Core ML and the HEIF/AVIF codecs then
    /// fail quietly or crash.
    public static let canCreateIOSurface: Bool = IOSurface(properties: [
        .width: 1, .height: 1, .bytesPerElement: 4, .bytesPerRow: 4, .pixelFormat: 0x4247_5241, // 'BGRA'
    ]) != nil
}

import IOSurface

/// What an agent's Seatbelt profile can take away from this process without any error at the call site.
public enum SandboxProbe {
    /// Core ML and ImageIO's HEIF/AVIF codecs render into IOSurfaces. Codex's workspace-write profile denies
    /// `IOSurfaceRootUserClient`; there even a 1×1 surface can't be created, and Core ML and those codecs fail
    /// quietly or crash. Checked once per process.
    public static let canCreateIOSurface: Bool = IOSurface(properties: [
        .width: 1, .height: 1, .bytesPerElement: 4, .bytesPerRow: 4, .pixelFormat: 0x4247_5241, // 'BGRA'
    ]) != nil
}

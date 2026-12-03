// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

/// The scanner firmware built into this binary, when a checked copy of
/// 1300_0C26.nal was in this directory as `firmware.nal` at build time
/// (`make firmware` puts it there). The file
/// is PFU's and is never committed; a binary built with it is for the
/// machine it was built on and must not be published.
public enum EmbeddedFirmware {
    public static var fileData: [UInt8]? {
        #if SCANSNAP_EMBEDDED_FIRMWARE
        PackageResources.firmware_nal
        #else
        nil
        #endif
    }
}

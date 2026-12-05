// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation

/// The resolved settings in typed form. Built only from validated values, so
/// the conversions here cannot fail.
public struct Settings: Equatable, Sendable {
    public enum Sides: String, CaseIterable, Sendable { case duplex, front, back }
    public enum DuplexOrder: String, CaseIterable, Sendable { case normal, swapped }
    public enum Multifeed: String, CaseIterable, Sendable { case off, length }
    public enum Deskew: String, CaseIterable, Sendable { case off, edges, text, auto }
    public enum Rotation: Equatable, Sendable {
        case auto
        case degrees(Int)
    }
    public enum Blank: String, CaseIterable, Sendable { case auto, keep, drop }
    public enum Mode: String, CaseIterable, Sendable { case auto, color, gray, mono }
    public enum Background: String, CaseIterable, Sendable { case auto, white, keep }
    public enum Binarize: String, CaseIterable, Sendable { case adaptive, fixed }
    public enum Languages: Equatable, Sendable {
        case auto
        case tags([String])
    }
    public enum OCRPages: Equatable, Sendable {
        case all, first
        case count(Int)
    }
    public enum Sidecar: String, CaseIterable, Sendable { case off, txt, md }
    public enum Refine: String, CaseIterable, Sendable { case off, math }
    public enum Format: String, CaseIterable, Sendable {
        case pdf, jpeg, tiff, png

        public var fileExtension: String {
            switch self {
            case .pdf: "pdf"
            case .jpeg: "jpg"
            case .tiff: "tif"
            case .png: "png"
            }
        }

        /// The format a file extension selects, if any.
        public init?(fileExtension ext: String) {
            switch ext.lowercased() {
            case "pdf": self = .pdf
            case "jpg", "jpeg": self = .jpeg
            case "tif", "tiff": self = .tiff
            case "png": self = .png
            default: return nil
            }
        }
    }
    public enum KeepRaw: Equatable, Sendable {
        case always, never
        case duration(TimeSpan)
    }
    public enum PageSize: Equatable, Sendable {
        case auto
        case fixed(PaperSize)
    }
    public enum ColorCompression: String, CaseIterable, Sendable { case jpeg, flate }
    public enum MonoCompression: String, CaseIterable, Sendable { case g4, flate }
    /// For gray and color pages; mono pages are always Group 4.
    public enum TIFFCompression: String, CaseIterable, Sendable { case lzw, zip, jpeg, none }

    public struct Scan: Equatable, Sendable {
        public var sides: Sides
        public var resolution: Int
        public var duplexOrder: DuplexOrder
        public var multifeed: Multifeed
        public var multifeedTolerance: Length
        public var finishOnClose: Bool
    }

    public struct Page: Equatable, Sendable {
        public var size: PageSize
        public var snap: [PaperSize]
        public var snapTolerance: Length
        public var crop: Bool
        public var deskew: Deskew
        public var dewarp: Bool
        public var rotate: Rotation
        public var rotateBack: Rotation
        public var blank: Blank
        public var blankThreshold: Double
    }

    public struct Image: Equatable, Sendable {
        public var mode: Mode
        public var depth: Int
        public var background: Background
        public var binarize: Binarize
        public var threshold: Int
        public var brightness: Int
        public var textContrast: Bool
        public var bleedThrough: Bool
        public var despeckle: Int
        public var streaks: Bool
        public var dust: Bool
        public var edgeFill: Length
        public var gamma: Double
    }

    public struct OCR: Equatable, Sendable {
        public var enabled: Bool
        public var languages: Languages
        public var pages: OCRPages
        public var sidecar: Sidecar
        public var refine: Refine = .off
    }

    public struct Output: Equatable, Sendable {
        public struct PDF: Equatable, Sendable {
            public var colorCompression: ColorCompression
            public var quality: Int
            public var monoCompression: MonoCompression
            public var metadata: Bool
        }
        public var format: Format
        /// As written: `~` and `.` are resolved when the session starts.
        public var directory: String
        public var split: Int
        /// The resolution gray and color pages are stored at, when below the
        /// scan's; nil for "scan".
        public var colorResolution: Int?
        public var overwrite: Bool
        public var keepRaw: KeepRaw
        public var open: Bool
        public var pdf: PDF
        public var jpegQuality: Int
        public var tiffCompression: TIFFCompression
    }

    public struct Name: Equatable, Sendable {
        public var template: NameTemplate
        /// Give names the form of those in the output directory.
        public var follow: Bool
        public var fallback: NameTemplate
        public var extract: Bool
        public var examples: Int
        public var instructions: String
        public var dateFormat: String
        public var timeFormat: String
        public var separator: String
        public var maxWords: Int
        public var ascii: Bool
        public var counterDigits: Int
        /// Apply the rules of names.toml.
        public var rules: Bool = true
    }

    public var description: String
    /// `{profile}`: the name of the last `--profile`, or `default`.
    public var profileName: String
    public var scan: Scan
    public var page: Page
    public var image: Image
    public var ocr: OCR
    public var output: Output
    public var name: Name

    /// `table` gives the size of a name in `page.size` and `page.snap`.
    init(values v: [String: TOMLValue], profileName: String, sizes table: PaperSizes) {
        func str(_ p: String) -> String { if case let .string(s) = v[p]! { s } else { fatalError(p) } }
        func int(_ p: String) -> Int { if case let .integer(i) = v[p]! { Int(i) } else { fatalError(p) } }
        func dbl(_ p: String) -> Double { if case let .float(d) = v[p]! { d } else { fatalError(p) } }
        func bool(_ p: String) -> Bool { if case let .bool(b) = v[p]! { b } else { fatalError(p) } }
        func len(_ p: String) -> Length { Length(parsing: str(p))! }
        func tpl(_ p: String) -> NameTemplate { try! NameTemplate(parsing: str(p)) }
        func rot(_ p: String) -> Rotation {
            if case let .integer(i) = v[p]! { .degrees(Int(i)) } else { .auto }
        }
        func sizes(_ p: String) -> [PaperSize] {
            guard case let .array(items) = v[p]! else { fatalError(p) }
            return items.map { if case let .string(s) = $0 { table.resolve(s) } else { fatalError(p) } }
        }

        description = str("description")
        self.profileName = profileName
        scan = Scan(
            sides: Sides(rawValue: str("scan.sides"))!,
            resolution: int("scan.resolution"),
            duplexOrder: DuplexOrder(rawValue: str("scan.duplex_order"))!,
            multifeed: Multifeed(rawValue: str("scan.multifeed"))!,
            multifeedTolerance: len("scan.multifeed_tolerance"),
            finishOnClose: bool("scan.finish_on_close")
        )
        let size = str("page.size")
        page = Page(
            size: size == "auto" ? .auto : .fixed(table.resolve(size)),
            snap: sizes("page.snap"),
            snapTolerance: len("page.snap_tolerance"),
            crop: bool("page.crop"),
            deskew: Deskew(rawValue: str("page.deskew"))!,
            dewarp: bool("page.dewarp"),
            rotate: rot("page.rotate"),
            rotateBack: rot("page.rotate_back"),
            blank: Blank(rawValue: str("page.blank"))!,
            blankThreshold: dbl("page.blank_threshold")
        )
        image = Image(
            mode: Mode(rawValue: str("image.mode"))!,
            depth: int("image.depth"),
            background: Background(rawValue: str("image.background"))!,
            binarize: Binarize(rawValue: str("image.binarize"))!,
            threshold: int("image.threshold"),
            brightness: int("image.brightness"),
            textContrast: bool("image.text_contrast"),
            bleedThrough: bool("image.bleed_through"),
            despeckle: int("image.despeckle"),
            streaks: bool("image.streaks"),
            dust: bool("image.dust"),
            edgeFill: len("image.edge_fill"),
            gamma: dbl("image.gamma")
        )
        let languages: Languages
        if case let .array(items) = v["ocr.languages"]! {
            languages = .tags(items.map { if case let .string(s) = $0 { s } else { fatalError() } })
        } else {
            languages = .auto
        }
        let pages: OCRPages = switch v["ocr.pages"]! {
        case .string("first"): .first
        case let .integer(n): .count(Int(n))
        default: .all
        }
        ocr = OCR(
            enabled: bool("ocr.enabled"),
            languages: languages,
            pages: pages,
            sidecar: Sidecar(rawValue: str("ocr.sidecar"))!,
            refine: Refine(rawValue: str("ocr.refine"))!
        )
        let keepRaw: KeepRaw = switch str("output.keep_raw") {
        case "always": .always
        case "never": .never
        case let s: .duration(TimeSpan(parsing: s)!)
        }
        let colorResolution: Int? = if case let .integer(i) = v["output.color_resolution"]! { Int(i) } else { nil }
        output = Output(
            format: Format(rawValue: str("output.format"))!,
            directory: str("output.directory"),
            split: int("output.split"),
            colorResolution: colorResolution,
            overwrite: bool("output.overwrite"),
            keepRaw: keepRaw,
            open: bool("output.open"),
            pdf: .init(
                colorCompression: ColorCompression(rawValue: str("output.pdf.color_compression"))!,
                quality: int("output.pdf.quality"),
                monoCompression: MonoCompression(rawValue: str("output.pdf.mono_compression"))!,
                metadata: bool("output.pdf.metadata")
            ),
            jpegQuality: int("output.jpeg.quality"),
            tiffCompression: TIFFCompression(rawValue: str("output.tiff.compression"))!
        )
        name = Name(
            template: tpl("name.template"),
            follow: bool("name.follow"),
            fallback: tpl("name.fallback"),
            extract: bool("name.extract"),
            examples: int("name.examples"),
            instructions: str("name.instructions"),
            dateFormat: str("name.date_format"),
            timeFormat: str("name.time_format"),
            separator: str("name.separator"),
            maxWords: int("name.max_words"),
            ascii: bool("name.ascii"),
            counterDigits: int("name.counter_digits"),
            rules: bool("name.rules")
        )
    }
}

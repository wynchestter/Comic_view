import SwiftUI
import PDFKit // For PDF handling
import UniformTypeIdentifiers // For file importing
import ZIPFoundation // For handling ZIP and EPUB (which is ZIP-based)
import EPUBKit // For parsing EPUB structure
import WebKit // For rendering HTML pages in EPUB
import UIKit // For UIImage and rendering

// MARK: - Data Models

/// Represents the reading direction of the comic.
enum ReadingDirection: String, CaseIterable, Identifiable {
    case leftToRight = "Left to Right"
    case rightToLeft = "Right to Left"

    var id: String { self.rawValue }
}

/// Represents a single comic book in the user's library.
struct Comic: Identifiable, Hashable {
    let id = UUID()
    let title: String
    let coverImageName: String // Path to cover image
    let pages: [String] // Paths to page files (images or HTML)
    let fileURL: URL? // The URL to the source file (ZIP, PDF, etc.)
    let baseDir: URL? // Directory where files are extracted

    // A sample comic for demonstration purposes
    static let sample = Comic(
        title: "Sample Comic",
        coverImageName: "book.closed.fill", // Using SFSymbols for placeholder
        pages: (1...10).map { "page\($0)" }, // Dummy page names
        fileURL: nil,
        baseDir: nil
    )
    
    // MARK: - Hashable & Equatable Conformance
    // We need to manually conform to Hashable because URL is not hashable by default.
    // We will use the unique 'id' for hashing and equality checks.
    
    static func == (lhs: Comic, rhs: Comic) -> Bool {
        lhs.id == rhs.id
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
}

// MARK: - Display Item for Reader

enum DisplayItem {
    case single(String)
    case double(String, String) // leftPage, rightPage (screen left and right)
}

// MARK: - Main App Structure

@main
struct ComicReaderApp: App {
    // @StateObject to keep the library alive throughout the app's lifecycle.
    @StateObject private var library = ComicLibrary()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(library)
        }
    }
}

// MARK: - Main Content View with Tab Navigation

struct ContentView: View {
    var body: some View {
        // TabView for the main navigation of the app.
        TabView {
            LibraryView()
                .tabItem {
                    Label("Library", systemImage: "books.vertical.fill")
                }

            SettingsView()
                .tabItem {
                    Label("Settings", systemImage: "gear")
                }
        }
        .accentColor(.purple) // Theming the app
    }
}

// MARK: - Comic Library Management

class ComicLibrary: ObservableObject {
    @Published var comics: [Comic] = [Comic.sample] // Start with a sample comic

    /// Adds a comic to the library from a given URL.
    /// This is where you'll process the imported files.
    func addComic(from url: URL) {
        // Securely access the file's content
        guard url.startAccessingSecurityScopedResource() else {
            print("Failed to access security scoped resource.")
            return
        }

        defer {
            url.stopAccessingSecurityScopedResource()
        }

        let title = url.deletingPathExtension().lastPathComponent
        let sanitizedTitle = title.replacingOccurrences(of: "/", with: "-") // Sanitize for file system

        // Get documents directory for storing extracted files
        let fm = FileManager.default
        guard let docsDir = fm.urls(for: .documentDirectory, in: .userDomainMask).first else {
            print("Unable to access documents directory.")
            return
        }
        let comicsDir = docsDir.appendingPathComponent("Comics")
        try? fm.createDirectory(at: comicsDir, withIntermediateDirectories: true, attributes: nil)
        let comicDir = comicsDir.appendingPathComponent(sanitizedTitle)
        try? fm.createDirectory(at: comicDir, withIntermediateDirectories: true, attributes: nil)

        // Process based on file type
        let fileExtension = url.pathExtension.lowercased()
        print("Processing file: \(title) with extension: \(fileExtension)")

        var coverImageName = "photo.fill" // Default placeholder
        var pages: [String] = []

        switch fileExtension {
        case "zip":
            (coverImageName, pages) = extractFromZip(url: url, to: comicDir)
        case "pdf":
            (coverImageName, pages) = extractFromPDF(url: url, to: comicDir)
        case "epub":
            (coverImageName, pages) = extractFromEPUB(url: url, to: comicDir)
        default:
            print("Unsupported file type: \(fileExtension)")
            return
        }

        // Create new comic
        let newComic = Comic(
            title: title,
            coverImageName: coverImageName,
            pages: pages,
            fileURL: url,
            baseDir: comicDir
        )

        // Add to the library on the main thread
        DispatchQueue.main.async {
            self.comics.append(newComic)
        }
    }

    /// Extracts images from a ZIP archive (e.g., CBZ format).
    private func extractFromZip(url: URL, to destinationDir: URL) -> (cover: String, pages: [String]) {
        guard let archive = Archive(url: url, accessMode: .read) else {
            print("Failed to open ZIP archive.")
            return ("photo.fill", [])
        }

        var extractedImages: [String] = []

        let imageExtensions = ["jpg", "jpeg", "png", "gif", "webp"]

        for entry in archive {
            let pathExtension = entry.path.lowercased().components(separatedBy: ".").last ?? ""
            if imageExtensions.contains(pathExtension) {
                let destPath = destinationDir.appendingPathComponent(entry.path)
                try? archive.extract(entry, to: destPath)
                extractedImages.append(destPath.path)
            }
        }

        // Sort images alphabetically (natural sort could be better, but simple for now)
        extractedImages.sort()

        let cover = extractedImages.first ?? "photo.fill"
        let pages = extractedImages

        return (cover, pages)
    }

    /// Extracts pages from a PDF as PNG images.
    private func extractFromPDF(url: URL, to destinationDir: URL) -> (cover: String, pages: [String]) {
        guard let pdfDoc = PDFDocument(url: url) else {
            print("Failed to load PDF document.")
            return ("photo.fill", [])
        }

        var extractedPages: [String] = []

        for i in 0..<pdfDoc.pageCount {
            guard let pdfPage = pdfDoc.page(at: i) else { continue }
            let mediaBox = pdfPage.bounds(for: .mediaBox)
            let size = mediaBox.size

            UIGraphicsBeginImageContextWithOptions(size, false, 0.0)
            guard let ctx = UIGraphicsGetCurrentContext() else { continue }

            ctx.saveGState()
            ctx.translateBy(x: 0, y: size.height)
            ctx.scaleBy(x: 1, y: -1)
            pdfPage.draw(with: .mediaBox, to: ctx)
            ctx.restoreGState()

            guard let image = UIGraphicsGetImageFromCurrentImageContext() else { continue }
            UIGraphicsEndImageContext()

            let pngPath = destinationDir.appendingPathComponent("page_\(i).png")
            try? image.pngData()?.write(to: pngPath)
            extractedPages.append(pngPath.path)
        }

        let cover = extractedPages.first ?? "photo.fill"
        return (cover, extractedPages)
    }

    /// Extracts content from an EPUB file.
    private func extractFromEPUB(url: URL, to destinationDir: URL) -> (cover: String, pages: [String]) {
        guard let archive = Archive(url: url, accessMode: .read) else {
            print("Failed to open EPUB archive.")
            return ("photo.fill", [])
        }

        // Extract all files to destinationDir
        for entry in archive {
            let destPath = destinationDir.appendingPathComponent(entry.path)
            let dirPath = destPath.deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: dirPath, withIntermediateDirectories: true)
            try? archive.extract(entry, to: destPath)
        }

        guard let document = EPUBDocument(url: url) else {
            print("Failed to parse EPUB document.")
            return ("photo.fill", [])
        }

        // Find cover
        var coverPath = "photo.fill"
        if let coverMeta = document.metadata.meta.first(where: { $0.name == "cover" }),
           let coverItem = document.manifest.items[coverMeta.content] {
            coverPath = destinationDir.appendingPathComponent(coverItem.path).path
        } else if let coverItem = document.manifest.items.values.first(where: { $0.properties.contains("cover-image") }) {
            coverPath = destinationDir.appendingPathComponent(coverItem.path).path
        }

        // Get pages from spine (full paths to HTML or images)
        var pages: [String] = []
        for spineItem in document.spine.items {
            if let manifestItem = document.manifest.items[spineItem.idref] {
                let pagePath = destinationDir.appendingPathComponent(manifestItem.path).path
                pages.append(pagePath)
            }
        }

        return (coverPath, pages)
    }
}


// MARK: - Library View

struct LibraryView: View {
    @EnvironmentObject var library: ComicLibrary
    @State private var isImporterPresented = false
    @State private var selectedComic: Comic?

    // Define the grid layout for the comic covers
    let columns = [
        GridItem(.adaptive(minimum: 150, maximum: 200), spacing: 20)
    ]

    var body: some View {
        NavigationView {
            ScrollView {
                LazyVGrid(columns: columns, spacing: 20) {
                    ForEach(library.comics) { comic in
                        Button(action: {
                            selectedComic = comic
                        }) {
                            ComicCoverView(comic: comic)
                        }
                    }
                }
                .padding()
            }
            .navigationTitle("My Library")
            .toolbar {
                // Button to open the file importer
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button(action: {
                        isImporterPresented = true
                    }) {
                        Image(systemName: "plus")
                    }
                }
            }
            // The file importer modifier
            .fileImporter(
                isPresented: $isImporterPresented,
                allowedContentTypes: [
                    .zip,
                    .pdf,
                    .epub // Built-in UTType for EPUB
                ],
                allowsMultipleSelection: true
            ) { result in
                switch result {
                case .success(let urls):
                    urls.forEach { library.addComic(from: $0) }
                case .failure(let error):
                    print("Error importing file: \(error.localizedDescription)")
                }
            }
            // Full-screen modal presentation for the reader view
            .fullScreenCover(item: $selectedComic) { comic in
                ReaderView(comic: comic)
            }
        }
        .navigationViewStyle(.stack) // Use stack style for a more traditional iPad navigation
    }
}

// MARK: - Comic Cover View

struct ComicCoverView: View {
    let comic: Comic

    var body: some View {
        VStack {
            // Try to load actual image, fallback to system image
            if let uiImage = UIImage(contentsOfFile: comic.coverImageName) {
                Image(uiImage: uiImage)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 150, height: 220)
                    .cornerRadius(8)
                    .shadow(radius: 5)
            } else {
                Image(systemName: comic.coverImageName)
                    .font(.system(size: 80))
                    .frame(width: 150, height: 220)
                    .background(Color.gray.opacity(0.2))
                    .cornerRadius(8)
                    .shadow(radius: 5)
                    .foregroundColor(.purple)
            }

            // Display the comic title
            Text(comic.title)
                .font(.headline)
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .frame(height: 50)
        }
        .padding(5)
    }
}

// MARK: - Web Page View (for rendering EPUB HTML pages)

struct WebPageView: UIViewRepresentable {
    let url: URL

    func makeUIView(context: Context) -> WKWebView {
        let webView = WKWebView()
        webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent().deletingLastPathComponent()) // Allow access to sibling directories if needed
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

// MARK: - Page View (Helper for rendering pages)

struct PageView: View {
    let page: String

    var body: some View {
        let pageURL = URL(fileURLWithPath: page)
        let pathExtension = pageURL.pathExtension.lowercased()
        let imageExtensions = ["jpg", "jpeg", "png", "gif", "webp"]

        if imageExtensions.contains(pathExtension), let uiImage = UIImage(contentsOfFile: page) {
            Image(uiImage: uiImage)
                .resizable()
                .scaledToFit()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.black)
        } else {
            WebPageView(url: pageURL)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.black)
        }
    }
}

// MARK: - Reader View

struct ReaderView: View {
    let comic: Comic
    @State private var currentPage: Int = 0
    @AppStorage("defaultReadingDirection") private var readingDirection: ReadingDirection = .leftToRight
    @AppStorage("showCoverAlone") private var showCoverAlone: Bool = false
    @Environment(\.presentationMode) var presentationMode

    // Computed property to get the pages in the correct reading order
    private var orderedPages: [String] {
        // The cover is separate, but since extracted, pages include content
        let contentPages = comic.pages
        let coverPage = comic.coverImageName
        
        switch readingDirection {
        case .leftToRight:
            return [coverPage] + contentPages
        case .rightToLeft:
            // For RTL, we reverse the content pages but keep the cover at the start.
            return [coverPage] + contentPages.reversed()
        }
    }

    // Computed property for display items (single or double pages)
    private var displayItems: [DisplayItem] {
        let pages = orderedPages
        if !showCoverAlone || pages.count < 2 {
            return pages.map { .single($0) }
        } else {
            var items: [DisplayItem] = [.single(pages[0])]
            let content = Array(pages[1...])
            for i in stride(from: 0, to: content.count, by: 2) {
                if i + 1 < content.count {
                    if readingDirection == .leftToRight {
                        // Left: earlier page, right: next page
                        items.append(.double(content[i], content[i+1]))
                    } else {
                        // For RTL: left: next page, right: earlier page (considering reading order)
                        items.append(.double(content[i+1], content[i]))
                    }
                } else {
                    items.append(.single(content[i]))
                }
            }
            return items
        }
    }

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.ignoresSafeArea()

            // Page-style TabView for swiping through pages
            TabView(selection: $currentPage) {
                ForEach(0..<displayItems.count, id: \.self) { index in
                    let item = displayItems[index]
                    Group {
                        switch item {
                        case .single(let page):
                            PageView(page: page)
                        case .double(let leftPage, let rightPage):
                            HStack(spacing: 0) {
                                PageView(page: leftPage)
                                PageView(page: rightPage)
                            }
                        }
                    }
                    .tag(index)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never)) // Hides the default page dots
            .ignoresSafeArea()

            // Overlay for controls
            ReaderControlsView(
                title: comic.title,
                currentPage: $currentPage,
                totalPages: displayItems.count,
                readingDirection: $readingDirection,
                onClose: {
                    presentationMode.wrappedValue.dismiss()
                }
            )
        }
    }
}

// MARK: - Reader Controls UI

struct ReaderControlsView: View {
    let title: String
    @Binding var currentPage: Int
    let totalPages: Int
    @Binding var readingDirection: ReadingDirection
    let onClose: () -> Void

    var body: some View {
        VStack {
            // Top control bar
            HStack {
                // Close button
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.title2)
                }
                .padding()

                Spacer()

                // Comic title
                Text(title)
                    .font(.headline)
                    .lineLimit(1)

                Spacer()

                // Reading direction toggle
                Picker("Reading Direction", selection: $readingDirection) {
                    ForEach(ReadingDirection.allCases) { direction in
                        Text(direction.rawValue).tag(direction)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 250)
                .padding()
            }
            .foregroundColor(.white)
            .background(Color.black.opacity(0.5))

            Spacer()

            // Bottom control bar with slider and page count
            VStack {
                // Page count display
                Text("\(currentPage + 1) of \(totalPages)")
                    .font(.caption)

                // Page navigation slider
                Slider(value: $currentPage.double, in: 0...Double(totalPages - 1), step: 1)
                    .padding(.horizontal)
            }
            .foregroundColor(.white)
            .padding()
            .background(Color.black.opacity(0.5))
        }
    }
}

// Helper to bind integer state to a slider which requires a Double
extension Binding where Value == Int {
    var double: Binding<Double> {
        Binding<Double>(
            get: { Double(self.wrappedValue) },
            set: { self.wrappedValue = Int($0) }
        )
    }
}


// MARK: - Settings View

struct SettingsView: View {
    @AppStorage("defaultReadingDirection") private var defaultReadingDirection: ReadingDirection = .leftToRight
    @AppStorage("showCoverAlone") private var showCoverAlone: Bool = false

    var body: some View {
        NavigationView {
            Form {
                Section(header: Text("Reading Preferences")) {
                    Picker("Default Reading Direction", selection: $defaultReadingDirection) {
                        ForEach(ReadingDirection.allCases) { direction in
                            Text(direction.rawValue).tag(direction)
                        }
                    }
                    .pickerStyle(.menu)
                    
                    Toggle("Show Cover Alone", isOn: $showCoverAlone)
                }
                
                Section(header: Text("About")) {
                    Text("Comic Reader App")
                    Text("Version 1.0.0")
                }
            }
            .navigationTitle("Settings")
        }
        .navigationViewStyle(.stack)
    }
}

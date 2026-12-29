import PhotosUI
import SwiftUI
import VisionKit

struct ContentView: View {
    @EnvironmentObject private var library: ScanLibrary
    @Environment(\.openURL) private var openURL
    @State private var showDocumentCamera = false
    @State private var showPhotoPicker = false
    @State private var selectedPhotos: [PhotosPickerItem] = []
    @State private var selectedDocument: ScanDocument?
    @State private var showPaywall = false
    @State private var isWorking = false
    @State private var errorMessage: String?
    @State private var supportCardVisible = true

    /// The library's support card already has a Donate button, so the strip waits until it scrolls away.
    private var showsDonateBar: Bool { library.documents.isEmpty || !supportCardVisible }

    var body: some View {
        NavigationStack {
            ZStack {
                SaneScanTheme.appBackground.ignoresSafeArea()
                mainContent
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { if showsDonateBar { donateBar } }
            .navigationTitle("SaneScan")
            .navigationBarTitleDisplayMode(.large)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbarBackground(SaneScanTheme.background.opacity(0.92), for: .navigationBar)
            .overlay { workingOverlay }
            .modifier(ScanSheets(
                showDocumentCamera: $showDocumentCamera,
                showPhotoPicker: $showPhotoPicker,
                selectedPhotos: $selectedPhotos,
                selectedDocument: $selectedDocument,
                showPaywall: $showPaywall,
                maxPhotoSelection: 50,
                createDocument: createDocument,
                importPhotos: importPhotos,
                reportError: { errorMessage = $0 }
            ))
            .alert("SaneScan", isPresented: errorBinding, actions: {
                Button("OK", role: .cancel) {}
            }, message: {
                Text(errorMessage ?? "")
            })
        }
        .tint(SaneScanTheme.accent)
        .preferredColorScheme(.dark)
    }

    /// Has its own strip at the bottom, so it never covers a scan in the list.
    private var donateBar: some View {
        Button {
            openURL(OpenSourceRelease.donationURL)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "heart.fill")
                    .foregroundStyle(.pink)
                Text("Donate")
            }
            .font(.headline)
            .foregroundStyle(SaneScanTheme.primaryText)
            .padding(.horizontal, 18)
            .padding(.vertical, 6)
            .frame(minHeight: 44)
            .background(SaneScanTheme.premiumGradient, in: Capsule())
        }
        .accessibilityIdentifier("sticky-donate")
        .accessibilityLabel("Donate")
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
        .background {
            SaneScanTheme.background
                .overlay(alignment: .top) {
                    Rectangle().fill(SaneScanTheme.hairline).frame(height: 1)
                }
                .ignoresSafeArea(edges: [.bottom, .horizontal])
        }
    }

    @ViewBuilder
    private var mainContent: some View {
        if let issue = library.storageIssue {
            ContentUnavailableView {
                Label("Library Unavailable", systemImage: "doc.badge.ellipsis")
            } description: {
                Text(issue)
            } actions: {
                Button("Try Again") { library.load() }
                    .accessibilityIdentifier("retry-library")
            }
        } else if library.documents.isEmpty {
            EmptyLibraryView(
                onScan: startDocumentScan,
                onImport: startPhotoImport
            )
        } else {
            LibraryView(
                documents: library.documents,
                quota: library.quota(hasPro: true),
                isPro: true,
                onUpgrade: { openURL(OpenSourceRelease.donationURL) },
                onScan: startDocumentScan,
                onImport: startPhotoImport,
                onSelect: { selectedDocument = $0 },
                onDelete: { document in
                    do { try library.delete(document) }
                    catch { errorMessage = error.localizedDescription }
                },
                supportCardVisible: $supportCardVisible
            )
        }
    }

    @ViewBuilder
    private var workingOverlay: some View {
        if isWorking {
            ProgressView()
                .controlSize(.large)
                .tint(SaneScanTheme.accent)
                .padding(24)
                .premiumPanel()
                .accessibilityIdentifier("working-progress")
        }
    }

    private var errorBinding: Binding<Bool> {
        Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )
    }

    private func startDocumentScan() {
        if VNDocumentCameraViewController.isSupported {
            showDocumentCamera = true
        } else {
            showPhotoPicker = true
        }
    }

    private func startPhotoImport() {
        showPhotoPicker = true
    }

    private func importPhotos(_ items: [PhotosPickerItem]) async {
        guard !items.isEmpty else { return }
        selectedPhotos = []
        isWorking = true
        defer { isWorking = false }

        do {
            var files: [Data?] = []
            for item in items {
                try await files.append(item.loadTransferable(type: Data.self))
            }
            let (images, warning) = try ScanLibrary.readableImages(from: files)
            await createDocument(from: images, mode: .photo)
            if errorMessage == nil { errorMessage = warning }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func createDocument(from images: [UIImage], mode: ScanMode) async {
        guard !images.isEmpty else { return }
        isWorking = true
        defer { isWorking = false }

        do {
            _ = try await library.createDocument(from: images, mode: mode)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private struct EmptyLibraryView: View {
    let onScan: () -> Void
    let onImport: () -> Void
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    /// An iPhone on its side is too short for the stack, so the mark sits beside the words.
    private var isShort: Bool { verticalSizeClass == .compact }

    var body: some View {
        let layout = isShort ? AnyLayout(HStackLayout(spacing: 32)) : AnyLayout(VStackLayout(spacing: 24))
        layout {
            ArchiveMark(size: isShort ? 112 : 142)
            actions
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var actions: some View {
        VStack(spacing: 24) {
            Text("Start your archive")
                .font(.system(size: isShort ? 32 : 40, weight: .bold))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .foregroundStyle(SaneScanTheme.primaryText)
                .shadow(color: SaneScanTheme.accentDeep.opacity(0.36), radius: 14, x: 0, y: 6)
                .accessibilityIdentifier("empty-title")

            ScanImportButtons(onScan: onScan, onImport: onImport)

            PrivacyPolicyLink()
        }
        .frame(maxWidth: 360)
    }
}

private struct PrivacyPolicyLink: View {
    var body: some View {
        Link("Privacy Policy", destination: OpenSourceRelease.privacyURL)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(SaneScanTheme.accentSoft)
            .frame(minHeight: 44)
            .accessibilityIdentifier("privacy-policy")
    }
}

/// Side by side, or one above the other when the text size leaves no room for both.
private struct ScanImportButtons: View {
    let onScan: () -> Void
    let onImport: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    var body: some View {
        let stacked = dynamicTypeSize.isAccessibilitySize && horizontalSizeClass == .compact
        let layout = stacked ? AnyLayout(VStackLayout(spacing: 14)) : AnyLayout(HStackLayout(spacing: 14))
        layout {
            PrimaryActionButton(title: "Scan", systemImage: "camera.viewfinder", action: onScan)
                .accessibilityIdentifier("scan-button")

            SecondaryActionButton(title: "Import", systemImage: "photo", action: onImport)
                .accessibilityIdentifier("import-button")
        }
    }
}

private struct LibraryView: View {
    let documents: [ScanDocument]
    let quota: ScanQuota
    let isPro: Bool
    let onUpgrade: () -> Void
    let onScan: () -> Void
    let onImport: () -> Void
    let onSelect: (ScanDocument) -> Void
    let onDelete: (ScanDocument) -> Void
    @Binding var supportCardVisible: Bool
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    /// Two columns of scans where there is room, lined up with the two buttons above them.
    private var columns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: 14, alignment: .top), count: horizontalSizeClass == .regular ? 2 : 1)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                QuotaCard(quota: quota, isPro: isPro, onUpgrade: onUpgrade)
                    .background {
                        GeometryReader { card in
                            let visible = card.frame(in: .scrollView(axis: .vertical)).maxY > 0
                            Color.clear
                                .onAppear { supportCardVisible = visible }
                                .onChange(of: visible) { _, now in supportCardVisible = now }
                        }
                    }

                ScanImportButtons(onScan: onScan, onImport: onImport)

                LazyVGrid(columns: columns, spacing: 14) {
                    ForEach(documents) { document in
                        ScanRow(document: document)
                            .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 8))
                            .onTapGesture { onSelect(document) }
                            .contextMenu {
                                Button(role: .destructive) {
                                    onDelete(document)
                                } label: {
                                    Label("Delete", systemImage: "trash")
                                }
                                .tint(.red)
                            }
                            .accessibilityAddTraits(.isButton)
                            .accessibilityIdentifier("scan-row-\(document.id.uuidString)")
                    }
                }

                PrivacyPolicyLink()
            }
            .titleAlignedMargins()
            .padding(.vertical, 16)
        }
        .scrollContentBackground(.hidden)
        .background(SaneScanTheme.appBackground)
        .accessibilityIdentifier("library-view")
    }
}

private struct QuotaCard: View {
    let quota: ScanQuota
    let isPro: Bool
    let onUpgrade: () -> Void

    /// The button drops below the words when they would not fit on one line beside it.
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                summary
                Spacer(minLength: 8)
                donateButton(fillsWidth: false)
            }
            VStack(spacing: 14) {
                summary.frame(maxWidth: .infinity, alignment: .leading)
                donateButton(fillsWidth: true)
            }
        }
        .padding(16)
        .premiumPanel()
    }

    private func donateButton(fillsWidth: Bool) -> some View {
        GradientActionPill(title: "Donate", fillsWidth: fillsWidth, action: onUpgrade)
            .accessibilityIdentifier("sticky-donate-card")
    }

    private var summary: some View {
        HStack(spacing: 12) {
            Image(systemName: isPro ? "checkmark.seal.fill" : "gauge.with.dots.needle.67percent")
                .font(.system(size: 24, weight: .bold))
                .foregroundStyle(isPro ? SaneScanTheme.proGradient : SaneScanTheme.archiveGradient)
                .frame(width: 46, height: 46)
                .background(SaneScanTheme.blueDeep.opacity(0.74), in: RoundedRectangle(cornerRadius: 8))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(isPro ? SaneScanTheme.green.opacity(0.5) : SaneScanTheme.warmHairline, lineWidth: 1)
                )

            VStack(alignment: .leading, spacing: 2) {
                Text("Free and open source")
                    .font(.headline)
                    .foregroundStyle(SaneScanTheme.primaryText)
                Text("Every scan tool stays unlocked")
                    .font(.subheadline)
                    .foregroundStyle(SaneScanTheme.secondaryText)
            }
        }
    }
}

private struct ScanRow: View {
    let document: ScanDocument

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: document.mode == .photo ? "photo" : "doc.text.viewfinder")
                .font(.system(size: 22))
                .foregroundStyle(SaneScanTheme.accentSoft)
                .frame(width: 46, height: 46)
                .background(SaneScanTheme.blueDeep, in: RoundedRectangle(cornerRadius: 8))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(SaneScanTheme.accent.opacity(0.5), lineWidth: 1)
                )

            VStack(alignment: .leading, spacing: 5) {
                Text(document.title)
                    .font(.headline)
                    .lineLimit(2)
                    .foregroundStyle(SaneScanTheme.primaryText)
                Text("\(document.pages.count) page\(document.pages.count == 1 ? "" : "s")")
                    .font(.subheadline)
                    .foregroundStyle(SaneScanTheme.secondaryText)
            }

            Spacer()

            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(SaneScanTheme.secondaryText)
        }
        .padding(16)
        .premiumPanel()
    }
}

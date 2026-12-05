import AVFoundation
import SwiftUI
import VisionKit

/// Scan one drink at a time: frame its name and description in the box,
/// capture, check what was read, and add it to the park as a personal drink.
struct MenuScanSheet: View {
    let park: Park

    @EnvironmentObject private var store: PassportStore
    @Environment(\.dismiss) private var dismiss

    private enum Stage {
        case checking
        case camera
        case review
        case unavailable
    }

    @State private var stage: Stage = .checking
    @State private var captureTrigger = 0
    @State private var emptyCapture = false
    @State private var lines: [String] = []
    @State private var name = ""
    @State private var details = ""
    @State private var venue = ""
    @State private var area = ""
    @State private var nonAlcoholic = false
    @State private var addedCount = 0
    @AppStorage(NewDrinkPublishing.preferenceKey) private var publishToCatalog = false
    @State private var isSending = false
    /// Set when the drink was saved here but publishing it failed.
    @State private var publishFailure: String?
    /// Where to go once a failed publish has been acknowledged.
    @State private var scanAgainAfterNotice = false
    /// The scan box once it has been resized; nil means the default box.
    @State private var customBox: CGRect?
    /// The box as it was when the current corner drag began.
    @State private var dragStart: CGRect?

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        NavigationStack {
            content
                .navigationTitle(stage == .review ? "Check the drink" : "Scan a drink")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(addedCount == 0 ? "Cancel" : "Done") {
                            dismiss()
                        }
                    }
                    if stage == .review {
                        ToolbarItem(placement: .confirmationAction) {
                            if isSending {
                                ProgressView()
                            } else if publishFailure == nil {
                                Button("Add") {
                                    add(thenScanAgain: false)
                                }
                                .disabled(trimmedName.isEmpty)
                            }
                        }
                    }
                }
        }
        .task {
            await checkCamera()
        }
    }

    @ViewBuilder
    private var content: some View {
        switch stage {
        case .checking:
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .camera:
            cameraStage
        case .review, .unavailable:
            reviewForm
        }
    }

    // MARK: Camera

    private var cameraStage: some View {
        GeometryReader { geo in
            let box = currentBox(in: geo.size)
            ZStack {
                LiveTextScanner(region: box, captureTrigger: captureTrigger) { blocks in
                    review(blocks)
                }

                // Dim everything outside the box.
                Path { path in
                    path.addRect(CGRect(origin: .zero, size: geo.size))
                    path.addRect(box)
                }
                .fill(Color.black.opacity(0.55), style: FillStyle(eoFill: true))
                .allowsHitTesting(false)

                Rectangle()
                    .strokeBorder(Color.white, lineWidth: 2)
                    .frame(width: box.width, height: box.height)
                    .position(x: box.midX, y: box.midY)
                    .allowsHitTesting(false)

                VStack(spacing: 12) {
                    Text(emptyCapture
                         ? "No text was in the box. Move closer and hold steady."
                         : "Drag the corners to fit one drink's name and description. Pinch to zoom.")
                        .font(.subheadline.weight(.medium))
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 24)
                        .padding(.top, 16)
                    if addedCount > 0 {
                        Text("\(addedCount) added to \(park.name)")
                            .font(.footnote)
                            .foregroundStyle(.white.opacity(0.8))
                    }
                    Spacer()
                    Button {
                        emptyCapture = false
                        captureTrigger += 1
                    } label: {
                        ZStack {
                            Circle().fill(Color.white).frame(width: 68, height: 68)
                            Circle().strokeBorder(Color.black.opacity(0.8), lineWidth: 2).frame(width: 58, height: 58)
                        }
                        .frame(width: 80, height: 80)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Capture the text in the box")
                    Button("Type it in instead") {
                        startReview(with: DrinkTextParser.Result(name: "", details: "", lines: []))
                    }
                    .font(.subheadline)
                    .foregroundStyle(.white)
                    .frame(minHeight: 44)
                    .padding(.bottom, 8)
                }

                // On top of everything, so the corners can always be grabbed.
                ForEach(BoxCorner.allCases, id: \.self) { corner in
                    cornerHandle(corner, box: box, bounds: geo.size)
                }
            }
        }
        .background(Color.black)
    }

    // MARK: Scan box

    /// One corner of the box. Dragging it moves that corner; the opposite
    /// corner stays put. Only the corners take touches, so pinch-to-zoom
    /// still works everywhere else.
    private func cornerHandle(_ corner: BoxCorner, box: CGRect, bounds: CGSize) -> some View {
        Circle()
            .fill(Color.white)
            .frame(width: 18, height: 18)
            .shadow(color: .black.opacity(0.5), radius: 2)
            .frame(width: 56, height: 56)
            .contentShape(Rectangle())
            .position(corner.point(in: box))
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let start = dragStart ?? box
                        if dragStart == nil {
                            dragStart = box
                        }
                        customBox = Self.resized(start, corner: corner, by: value.translation, in: bounds)
                    }
                    .onEnded { _ in
                        dragStart = nil
                    }
            )
            .accessibilityLabel("\(corner.label) corner of the scan box")
            .accessibilityHint("Drag to resize the box")
    }

    /// The resized box if there is one and it still fits the view, otherwise
    /// the default.
    private func currentBox(in size: CGSize) -> CGRect {
        let limits = Self.boxLimits(in: size)
        if let customBox, limits.contains(customBox) {
            return customBox
        }
        return Self.scanBox(in: size)
    }

    /// Where the box may go: inside the view, and clear of the shutter.
    private static func boxLimits(in size: CGSize) -> CGRect {
        let bottom = max(size.height - 150, size.height * 0.5)
        return CGRect(x: 8, y: 8, width: max(size.width - 16, 0), height: max(bottom - 8, 0))
    }

    private static func resized(_ start: CGRect, corner: BoxCorner, by translation: CGSize, in size: CGSize) -> CGRect {
        let limits = boxLimits(in: size)
        let minWidth: CGFloat = 120
        let minHeight: CGFloat = 56
        var minX = start.minX
        var maxX = start.maxX
        var minY = start.minY
        var maxY = start.maxY

        if corner.isLeft {
            minX = min(max(start.minX + translation.width, limits.minX), maxX - minWidth)
        } else {
            maxX = max(min(start.maxX + translation.width, limits.maxX), minX + minWidth)
        }
        if corner.isTop {
            minY = min(max(start.minY + translation.height, limits.minY), maxY - minHeight)
        } else {
            maxY = max(min(start.maxY + translation.height, limits.maxY), minY + minHeight)
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    /// A wide box across the upper middle of the view: a drink entry on a
    /// menu is a short stack of wide lines.
    private static func scanBox(in size: CGSize) -> CGRect {
        let width = max(size.width - 32, 0)
        let height = min(width * 0.5, size.height * 0.4)
        return CGRect(x: 16, y: size.height * 0.38 - height / 2, width: width, height: height)
    }

    private func checkCamera() async {
        guard stage == .checking else { return }
        let granted = await AVCaptureDevice.requestAccess(for: .video)
        if granted, DataScannerViewController.isSupported, DataScannerViewController.isAvailable {
            stage = .camera
        } else {
            stage = .unavailable
        }
    }

    private func review(_ blocks: [ScannedBlock]) {
        let result = DrinkTextParser.parse(blocks)
        if result.lines.isEmpty {
            emptyCapture = true
        } else {
            startReview(with: result)
        }
    }

    private func startReview(with result: DrinkTextParser.Result) {
        lines = result.lines
        name = result.name
        details = result.details
        nonAlcoholic = false
        stage = .review
    }

    // MARK: Review

    private var reviewForm: some View {
        Form {
            if stage == .unavailable {
                Section {
                    Text("The camera scanner is not available. Check that Park Pours is allowed to use the camera in Settings, or type the drink in below.")
                        .foregroundStyle(.secondary)
                }
            }

            Section {
                TextField("Drink name", text: $name)
                TextField("Description (optional)", text: $details, axis: .vertical)
                    .lineLimit(2...6)
                TextField("Bar or restaurant (optional)", text: $venue)
                TextField("Land or area (optional)", text: $area)
                Toggle("Non-alcoholic", isOn: $nonAlcoholic)
            } header: {
                Text("Adding to \(park.name)")
            } footer: {
                Text(NewDrinkPublishing.isCurator
                     ? "Fix anything the camera got wrong."
                     : "Fix anything the camera got wrong. The drink is yours only; it is not part of the official catalog.")
            }
            .disabled(isSending || publishFailure != nil)

            if let publishFailure {
                PublishFailureNotice(message: publishFailure)
                Section {
                    Button(scanAgainAfterNotice ? "Continue scanning" : "Done") {
                        finish(thenScanAgain: scanAgainAfterNotice)
                    }
                }
            } else if NewDrinkPublishing.isCurator {
                PublishToCatalogToggle(isOn: $publishToCatalog)
                    .disabled(isSending)
            }

            if lines.count > 1, publishFailure == nil {
                Section {
                    ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                        Button {
                            let result = DrinkTextParser.split(lines, nameIndex: index)
                            name = result.name
                            details = result.details
                        } label: {
                            Text(line)
                                .foregroundStyle(Color.primary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                } header: {
                    Text("Wrong name? Tap the line that is the name")
                }
            }

            if publishFailure != nil || isSending {
                EmptyView()
            } else if stage == .review {
                Section {
                    Button("Add and scan another") {
                        add(thenScanAgain: true)
                    }
                    .disabled(trimmedName.isEmpty)
                    Button("Scan again without adding") {
                        emptyCapture = false
                        stage = .camera
                    }
                }
            } else {
                Section {
                    Button("Add drink") {
                        add(thenScanAgain: false)
                    }
                    .disabled(trimmedName.isEmpty)
                }
            }
        }
    }

    private func add(thenScanAgain: Bool) {
        guard let drink = store.addDrink(
            name: trimmedName,
            venue: venue,
            area: area,
            details: details,
            nonAlcoholic: nonAlcoholic,
            to: park
        ) else { return }
        addedCount += 1

        guard NewDrinkPublishing.isCurator, publishToCatalog else {
            finish(thenScanAgain: thenScanAgain)
            return
        }
        isSending = true
        Task {
            let failure = await NewDrinkPublishing.publish(drink, in: park, store: store)
            isSending = false
            if let failure {
                scanAgainAfterNotice = thenScanAgain
                publishFailure = failure
            } else {
                finish(thenScanAgain: thenScanAgain)
            }
        }
    }

    private func finish(thenScanAgain: Bool) {
        publishFailure = nil
        if thenScanAgain {
            // Venue and area are kept: the next drink is usually on the same menu.
            emptyCapture = false
            stage = .camera
        } else {
            dismiss()
        }
    }
}

private enum BoxCorner: CaseIterable {
    case topLeft, topRight, bottomLeft, bottomRight

    var isLeft: Bool {
        self == .topLeft || self == .bottomLeft
    }

    var isTop: Bool {
        self == .topLeft || self == .topRight
    }

    var label: String {
        switch self {
        case .topLeft: return "Top left"
        case .topRight: return "Top right"
        case .bottomLeft: return "Bottom left"
        case .bottomRight: return "Bottom right"
        }
    }

    func point(in box: CGRect) -> CGPoint {
        CGPoint(x: isLeft ? box.minX : box.maxX, y: isTop ? box.minY : box.maxY)
    }
}

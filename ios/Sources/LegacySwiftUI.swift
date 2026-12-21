import PhotosUI
import SwiftUI
import UniformTypeIdentifiers
import UIKit

struct CompatibleNavigation<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        if #available(iOS 16, *) {
            NavigationStack { content() }
        } else {
            NavigationView(content: content).navigationViewStyle(.stack)
        }
    }
}

struct CompatibleEmptyState: View {
    let title: String
    let systemImage: String
    var description: Text? = nil

    init(_ title: String, systemImage: String, description: Text? = nil) {
        self.title = title
        self.systemImage = systemImage
        self.description = description
    }

    var body: some View {
        if #available(iOS 17, *) {
            ContentUnavailableView(title, systemImage: systemImage, description: description)
        } else {
            VStack(spacing: 10) {
                Image(systemName: systemImage).font(.largeTitle).foregroundStyle(.secondary)
                Text(title).font(.headline)
                description?.font(.subheadline).foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding()
        }
    }
}

struct CompatibleValueRow: View {
    let title: String
    let value: String

    init(_ title: String, value: String) {
        self.title = title
        self.value = value
    }

    var body: some View {
        if #available(iOS 16, *) {
            LabeledContent(title, value: value)
        } else {
            HStack {
                Text(title)
                Spacer()
                Text(value).foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
        }
    }
}

struct CompatibleMultilineField: View {
    let title: String
    @Binding var text: String
    let lines: ClosedRange<Int>
    @ScaledMetric private var lineHeight: CGFloat = 22

    init(_ title: String, text: Binding<String>, lines: ClosedRange<Int>) {
        self.title = title
        _text = text
        self.lines = lines
    }

    var body: some View {
        if #available(iOS 16, *) {
            TextField(title, text: $text, axis: .vertical).lineLimit(lines)
        } else {
            TextEditor(text: $text)
                .frame(minHeight: lineHeight * CGFloat(lines.lowerBound),
                       maxHeight: lineHeight * CGFloat(lines.upperBound))
                .overlay(alignment: .topLeading) {
                    if text.isEmpty {
                        Text(title).foregroundStyle(.secondary).padding(.top, 8).padding(.leading, 5)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
                .accessibilityLabel(title)
        }
    }
}

struct CompatibleShareButton<LabelView: View>: View {
    let item: URL
    @ViewBuilder var label: () -> LabelView
    @State private var showing = false

    var body: some View {
        if #available(iOS 16, *) {
            ShareLink(item: item, label: label)
        } else {
            Button { showing = true } label: { label() }
                .sheet(isPresented: $showing) { ActivitySheet(item: item) }
        }
    }
}

extension CompatibleShareButton where LabelView == Text {
    init(_ title: String, item: URL) {
        self.init(item: item) { Text(title) }
    }
}

private struct ActivitySheet: UIViewControllerRepresentable {
    let item: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [item], applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

struct CompatiblePhoto: Equatable {
    private let id = UUID()
    let loadData: () async throws -> Data?

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
}

struct CompatiblePhotoPicker<LabelView: View>: View {
    @Binding var selection: CompatiblePhoto?
    @ViewBuilder var label: () -> LabelView
    @State private var showing = false

    var body: some View {
        if #available(iOS 16, *) {
            SystemPhotoPicker(selection: $selection, label: label)
        } else {
            Button { showing = true } label: { label() }
                .sheet(isPresented: $showing) {
                    LegacyPhotoPicker { provider in
                        showing = false
                        guard let provider else { return }
                        selection = CompatiblePhoto {
                            try await withCheckedThrowingContinuation { continuation in
                                provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, error in
                                    if let error { continuation.resume(throwing: error) }
                                    else { continuation.resume(returning: data) }
                                }
                            }
                        }
                    }
                }
        }
    }
}

@available(iOS 16, *)
private struct SystemPhotoPicker<LabelView: View>: View {
    @Binding var selection: CompatiblePhoto?
    @ViewBuilder var label: () -> LabelView
    @State private var item: PhotosPickerItem?

    var body: some View {
        PhotosPicker(selection: $item, matching: .images, label: label)
            .onCompatibleChange(of: item) { _, item in
                guard let item else { return }
                selection = CompatiblePhoto { try await item.loadTransferable(type: Data.self) }
                self.item = nil
            }
    }
}

private struct LegacyPhotoPicker: UIViewControllerRepresentable {
    let onPick: (NSItemProvider?) -> Void

    func makeUIViewController(context: Context) -> PHPickerViewController {
        var configuration = PHPickerConfiguration()
        configuration.filter = .images
        let picker = PHPickerViewController(configuration: configuration)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ picker: PHPickerViewController, context: Context) {
        context.coordinator.onPick = onPick
    }

    func makeCoordinator() -> Coordinator { Coordinator(onPick: onPick) }

    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        var onPick: (NSItemProvider?) -> Void

        init(onPick: @escaping (NSItemProvider?) -> Void) { self.onPick = onPick }

        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            onPick(results.first?.itemProvider)
        }
    }
}

enum CompatibleDetent: Hashable {
    case medium, large, fraction(Double), height(Double)

    @available(iOS 16, *)
    var systemValue: PresentationDetent {
        switch self {
        case .medium: return .medium
        case .large: return .large
        case .fraction(let value): return .fraction(value)
        case .height(let value): return .height(value)
        }
    }
}

extension View {
    @ViewBuilder
    func compatibleDestination<Destination: View>(
        isPresented: Binding<Bool>, @ViewBuilder destination: @escaping () -> Destination
    ) -> some View {
        if #available(iOS 16, *) {
            navigationDestination(isPresented: isPresented, destination: destination)
        } else {
            background {
                NavigationLink(isActive: isPresented, destination: destination) { EmptyView() }
            }
        }
    }

    @ViewBuilder
    func onCompatibleChange<Value: Equatable>(
        of value: Value, initial: Bool = false, _ action: @escaping (Value, Value) -> Void
    ) -> some View {
        if #available(iOS 17, *) {
            onChange(of: value, initial: initial, action)
        } else {
            modifier(LegacyChangeObserver(value: value, initial: initial, action: action))
        }
    }

    @ViewBuilder
    func compatibleDetents(_ detents: Set<CompatibleDetent>) -> some View {
        if #available(iOS 16, *) { presentationDetents(Set(detents.map(\.systemValue))) }
        else { self }
    }

    @ViewBuilder
    func compatibleDragIndicator() -> some View {
        if #available(iOS 16, *) { presentationDragIndicator(.visible) }
        else { self }
    }

    @ViewBuilder
    func compatibleHeaderGlass(interactive: Bool = false) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26, *) {
            glassEffect(.regular.interactive(interactive), in: Circle())
        } else {
            background(.regularMaterial, in: Circle())
        }
        #else
        background(.regularMaterial, in: Circle())
        #endif
    }

    @ViewBuilder
    func compatibleNavigationBarVisible() -> some View {
        if #available(iOS 16, *) { toolbar(.visible, for: .navigationBar) }
        else { navigationBarHidden(false) }
    }

    @ViewBuilder
    func compatibleNavigationBarBackground(_ color: Color) -> some View {
        if #available(iOS 16, *) { toolbarBackground(color, for: .navigationBar) }
        else { self }
    }
}

struct HeaderGlassIcon: View {
    let systemName: String
    var color = Color.primary
    var interactive = false

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: 20))
            .foregroundStyle(color)
            .frame(width: 44, height: 44)
            .compatibleHeaderGlass(interactive: interactive)
            .contentShape(Rectangle())
    }
}

private struct LegacyChangeObserver<Value: Equatable>: ViewModifier {
    let value: Value
    let initial: Bool
    let action: (Value, Value) -> Void
    @State private var didAppear = false

    func body(content: Content) -> some View {
        content
            .onAppear {
                guard initial, !didAppear else { return }
                didAppear = true
                action(value, value)
            }
            .onChange(of: value) { [value] newValue in action(value, newValue) }
    }
}

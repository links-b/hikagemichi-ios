import SwiftUI

/// Displays the name and description returned in the walking route's landmarks.
struct SpotDetailView: View {
    let course: Course
    @Binding var index: Int
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            GeometryReader { geometry in
                TabView(selection: $index) {
                    ForEach(Array(course.spots.enumerated()), id: \.offset) { offset, spot in
                        VStack(spacing: 0) {
                            illustration
                                .frame(height: geometry.size.height * 0.52)
                            information(spot, at: offset)
                        }
                        .tag(offset)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
            }
            .background(Theme.surface)
            .navigationTitle("経由地")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("地図に戻る") { dismiss() }
                }
                if course.spots.count > 1 {
                    ToolbarItemGroup(placement: .bottomBar) {
                        Button("前の経由地", systemImage: "chevron.left") { index -= 1 }
                            .disabled(index == 0)
                        Spacer()
                        Button("次の経由地", systemImage: "chevron.right") { index += 1 }
                            .disabled(index >= course.spots.count - 1)
                    }
                }
            }
        }
    }

    private var illustration: some View {
        ZStack {
            Theme.surfaceMuted
            Image(systemName: "mappin.circle.fill")
                .font(.system(size: 88))
                .foregroundStyle(Theme.routeBlue)
        }
        .accessibilityHidden(true)
    }

    private func information(_ spot: Spot, at offset: Int) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if course.spots.count > 1 {
                    Text("\(offset + 1) / \(course.spots.count)")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Theme.inkSecondary)
                        .accessibilityLabel("経由地 \(course.spots.count) 件中 \(offset + 1) 件目")
                }
                Text(spot.name)
                    .font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
                if let note = spot.note, !note.isEmpty {
                    Text(note).font(.body)
                }
            }
            .foregroundStyle(Theme.ink)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.vertical, 18)
        }
        .background(Theme.surface)
    }
}

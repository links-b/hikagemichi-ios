import SwiftUI

/// Displays the name and description returned in the walking route's landmarks.
struct SpotDetailView: View {
    let course: Course
    @Binding var index: Int
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            TabView(selection: $index) {
                ForEach(Array(course.spots.enumerated()), id: \.offset) { offset, spot in
                    VStack(alignment: .leading, spacing: 16) {
                        Image(systemName: "mappin.circle.fill")
                            .font(.system(size: 60))
                            .foregroundStyle(Theme.routeBlue)
                            .accessibilityHidden(true)
                        Text(spot.name)
                            .font(.largeTitle.bold())
                            .accessibilityAddTraits(.isHeader)
                        if let note = spot.note, !note.isEmpty {
                            Text(note).font(.body)
                        }
                    }
                    .foregroundStyle(Theme.ink)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    .padding(32)
                    .tag(offset)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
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
}

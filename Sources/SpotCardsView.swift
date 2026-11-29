import SwiftUI

/// AWS の散歩結果に含まれるスポットを順番に表示する。
struct SpotCardsView: View {
    let course: Course
    @Binding var selectedIndex: Int
    var onOpen: () -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 12) {
                ForEach(Array(course.spots.enumerated()), id: \.offset) { index, spot in
                    Button {
                        selectedIndex = index
                        onOpen()
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("\(index + 1). \(spot.name)")
                                .font(.headline)
                                .foregroundStyle(Theme.ink)
                                .lineLimit(2)
                            if let note = spot.note, !note.isEmpty {
                                Text(note)
                                    .font(.subheadline)
                                    .foregroundStyle(Theme.inkSecondary)
                                    .lineLimit(2)
                            }
                        }
                        .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
                        .padding(12)
                        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14))
                        .overlay {
                            RoundedRectangle(cornerRadius: 14)
                                .stroke(index == selectedIndex ? Theme.routeBlue : Theme.hairline,
                                        lineWidth: index == selectedIndex ? 2 : 1)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(index == selectedIndex ? .isSelected : [])
                    .id(index)
                    .containerRelativeFrame(.horizontal, count: 1, span: 1, spacing: 12)
                }
            }
            .scrollTargetLayout()
        }
        .safeAreaPadding(.horizontal, 16)
        .scrollTargetBehavior(.viewAligned)
        .frame(height: 84)
        .scrollPosition(id: Binding(
            get: { Optional(selectedIndex) },
            set: { if let index = $0, index != selectedIndex { selectedIndex = index } }
        ))
    }
}

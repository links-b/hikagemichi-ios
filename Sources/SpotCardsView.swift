import SwiftUI

/// 横スワイプで送るスポットのカード。写真が無くてもレイアウトが崩れないこと。
struct SpotCardsView: View {
    let course: Course
    @Binding var selectedIndex: Int

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 12) {
                ForEach(Array(course.spots.enumerated()), id: \.element.id) { idx, spot in
                    SpotCard(course: course, spot: spot, number: idx + 1,
                             isSelected: idx == selectedIndex)
                        .id(idx)
                        .containerRelativeFrame(.horizontal, count: 1, span: 1, spacing: 12)
                        .onTapGesture { selectedIndex = idx }
                }
            }
            .scrollTargetLayout()
        }
        .safeAreaPadding(.horizontal, 16)
        .scrollTargetBehavior(.viewAligned)
        .frame(height: 148)                 // ScrollView が縦に伸びてカードが宙に浮くのを止める
        .scrollPosition(id: Binding(
            get: { Optional(selectedIndex) },
            set: { if let v = $0, v != selectedIndex { selectedIndex = v } }))
    }
}

private struct SpotCard: View {
    let course: Course
    let spot: Spot
    let number: Int
    let isSelected: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            SpotPhoto(name: spot.photo)
            VStack(alignment: .leading, spacing: 4) {
                Text("\(number). \(spot.name)")
                    .font(.headline)
                    .foregroundStyle(Theme.ink)
                    .lineLimit(2)
                if let note = spot.note, !note.isEmpty {
                    Text(note)
                        .font(.subheadline)
                        .foregroundStyle(Theme.inkSecondary)
                        .lineLimit(3)
                }
                Spacer(minLength: 2)
                Text("\(Fmt.minutes(course.walkMinutes(to: spot)))・\(Fmt.meters(course.distanceAlongRoute(to: spot)))")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Theme.inkSecondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(14)
        .frame(height: 132)
        .background(Theme.surface)
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(isSelected ? Theme.routeBlue : Theme.hairline,
                        lineWidth: isSelected ? 2.5 : 1))
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .shadow(color: .black.opacity(0.07), radius: 6, y: 2)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("スポット\(number)、\(spot.name)。\(spot.note ?? "")。"
            + "\(Fmt.minutes(course.walkMinutes(to: spot)))、\(Fmt.meters(course.distanceAlongRoute(to: spot)))")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

/// 写真が無いときはグレーの箱。大きさは必ず同じ。
private struct SpotPhoto: View {
    let name: String?

    private var image: UIImage? {
        guard let name else { return nil }
        let stem = (name as NSString).deletingPathExtension
        if let img = UIImage(named: name) ?? UIImage(named: stem) { return img }
        for ext in ["jpg", "jpeg", "png"] {
            if let url = Bundle.main.url(forResource: stem, withExtension: ext,
                                         subdirectory: "Resources/Photos")
                ?? Bundle.main.url(forResource: stem, withExtension: ext, subdirectory: "Photos")
                ?? Bundle.main.url(forResource: stem, withExtension: ext),
               let data = try? Data(contentsOf: url), let img = UIImage(data: data) {
                return img
            }
        }
        return nil
    }

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Theme.placeholder
                Image(systemName: "photo")
                    .font(.title3)
                    .foregroundStyle(Color(white: 0.62))
            }
        }
        .frame(width: 92, height: 104)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .accessibilityHidden(true)
    }
}

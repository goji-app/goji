import SwiftUI

struct GojiBrand: View {
    @AppStorage("goji.winter") private var winter = true
    var body: some View {
        TimelineView(.periodic(from: .now, by: 3600)) { context in
            let month = Calendar(identifier: .gregorian).component(.month, from: context.date)
            Image(winter && (month == 12 || month == 1) ? "GojiWinter" : "GojiMark")
                .resizable().scaledToFit().offset(y: winter && (month == 12 || month == 1) ? -4 : 0)
        }
    }
}

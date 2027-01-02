import SwiftUI

struct MessageView: View {
    let text: Text
    let color: Color

    init(message: String, color: Color) {
        self.init(text: Text(message), color: color)
    }

    init(text: Text, color: Color) {
        self.text = text
        self.color = color
    }

    var body: some View {
        text
            .font(.subheadline)
            .foregroundStyle(.primary)
            .padding()
            .messageBackground(color)
    }
}

extension View {
    func messageBackground(_ color: Color) -> some View {
        let shape = RoundedRectangle(cornerRadius: DS.Radius.md)
        return frame(maxWidth: .infinity, alignment: .leading)
            .background(color.quaternary)
            .clipShape(shape)
            .overlay(shape.stroke(color.tertiary, lineWidth: 1))
    }

    func standaloneListRow() -> some View {
        listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
    }
}

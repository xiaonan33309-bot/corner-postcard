import PencilKit
import SwiftUI

/// Sign with a finger or Apple Pencil. The signature is kept on this iPhone and reused on every postcard.
struct SignaturePad: View {
    let done: (UIImage?) -> Void
    @State private var canvas = PKCanvasView()

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                Text("在下面写下你的名字")
                    .font(Typeface.kaiScaled(15))
                    .foregroundStyle(.secondary)
                CanvasView(canvas: canvas)
                    .frame(height: 200)
                    .background(Palette.paper, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(alignment: .bottom) {
                        Rectangle().fill(Palette.muted.opacity(0.4)).frame(height: 1).padding(.horizontal, 24).padding(.bottom, 48)
                            .allowsHitTesting(false)
                    }
                HStack {
                    Button("清除") { canvas.drawing = PKDrawing() }
                    Spacer()
                    Button("改用打字的名字") { done(nil) }
                }
                .font(Typeface.kaiScaled(15))
                Spacer()
            }
            .padding(20)
            .navigationTitle(Text("手写签名"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        let drawing = canvas.drawing
                        // Nothing written: the signature there was stays.
                        guard !drawing.strokes.isEmpty else { return dismiss() }
                        let bounds = drawing.bounds.insetBy(dx: -6, dy: -6)
                        done(drawing.image(from: bounds, scale: 3))
                    }
                }
            }
        }
        .environment(\.colorScheme, .light)
        .presentationDetents([.medium])
    }

    struct CanvasView: UIViewRepresentable {
        let canvas: PKCanvasView

        func makeUIView(context: Context) -> PKCanvasView {
            canvas.drawingPolicy = .anyInput
            canvas.tool = PKInkingTool(.pen, color: .black, width: 5)
            canvas.backgroundColor = .clear
            canvas.isOpaque = false
            return canvas
        }

        func updateUIView(_ view: PKCanvasView, context: Context) {}
    }
}

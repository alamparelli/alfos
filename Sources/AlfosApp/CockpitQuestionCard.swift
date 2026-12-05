import SwiftUI
import AlfosCore

/// Menu-bar card for a question an automation asked via the `cockpit` channel,
/// awaiting the human's answer: a free-text answer (+ quick Oui/Non). The answer flows
/// back to the asking loop's next run through the same `FeedbackStore` injection
/// seam mail/iMessage replies use, so the channel is just transport.
struct CockpitQuestionCard: View {
    let question: FeedbackItem
    @ObservedObject var model: CockpitModel
    @State private var draft: String = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "questionmark.bubble.fill")
                    .font(.system(size: 11, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(Color.teal.gradient))
                if let a = question.automation, !a.isEmpty {
                    Text(a)
                        .font(.caption2.weight(.bold))
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Capsule().fill(Color.teal.opacity(0.18)))
                        .foregroundStyle(.teal)
                        .lineLimit(1)
                }
                Spacer()
                Text(relativeTime(question.createdAt)).font(.caption2).foregroundStyle(.secondary)
            }

            Text(question.text)
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 6) {
                TextField("Answer...", text: $draft)
                    .textFieldStyle(.roundedBorder)
                    .font(.subheadline)
                    .focused($focused)
                    .onSubmit { send(draft) }
                Button { send(draft) } label: {
                    Image(systemName: "paperplane.fill")
                }
                .buttonStyle(.borderedProminent).tint(.teal).controlSize(.small)
                .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
            }

            HStack(spacing: 8) {
                quick("Oui"); quick("Non")
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.teal.opacity(0.22), lineWidth: 1))
    }

    private func quick(_ label: String) -> some View {
        Button { send(label) } label: {
            Text(label).frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered).controlSize(.small)
    }

    private func send(_ text: String) {
        model.answerQuestion(question, text: text)
        draft = ""
    }
}

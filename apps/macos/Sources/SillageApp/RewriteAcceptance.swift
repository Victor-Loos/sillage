#if os(macOS)
import Foundation
import SillageCore

@MainActor
extension WorkspaceModel {
    /// One edit invalidates every remaining range through the normal text setter.
    /// Never reuse a second change from this comparison after applying the first.
    @discardableResult
    func acceptRewriteChange(_ change: RewriteChange, from comparison: RewriteComparison) -> Bool {
        let snapshot = comparison.snapshot
        guard !isRewriting, !comparison.exceedsLimit, !rewriteResult.isEmpty,
              documentID == snapshot.documentID,
              RewriteSnapshot.sameText(text, snapshot.original),
              RewriteSnapshot.sameText(rewriteResult, snapshot.proposal),
              comparison.changes.contains(change) else {
            notice = "Cette proposition n’est plus à jour. Relancez la reformulation."
            return false
        }
        do {
            let edit = try RichTextEdit(text: text, formatting: formatting, range: change.originalRange, replacement: change.after)
            formatting = edit.formatting
            text = edit.text
            analyzeNow()
            notice = "Passage appliqué. Relancez la reformulation pour obtenir de nouvelles propositions."
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }
}
#endif

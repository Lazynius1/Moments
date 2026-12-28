import Foundation

/// Ids que llegan de fuera (mensajes, enlaces, documentos de otros usuarios).
///
/// El SDK lanza una excepción de Objective-C, que Swift no puede capturar, cuando recibe
/// un id vacío o con `/`. Todo id que no haya generado la propia app pasa antes por aquí.
enum FirestoreID {
    nonisolated static func isValid(_ id: String) -> Bool {
        guard !id.isEmpty, id.utf8.count <= 1_500, !id.contains("/") else { return false }
        guard id != ".", id != ".." else { return false }
        return !(id.hasPrefix("__") && id.hasSuffix("__"))
    }

    /// Ids utilizables en una consulta, sin repetidos y en el mismo orden.
    nonisolated static func sanitized(_ ids: [String]) -> [String] {
        var seen = Set<String>()
        return ids.filter { isValid($0) && seen.insert($0).inserted }
    }
}

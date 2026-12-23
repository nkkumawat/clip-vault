import Foundation

public extension ItemStore {
    /// The applications most items were copied from, most frequent first.
    func sourceApplications(limit: Int = 12) -> [String] {
        let rows = (try? db.query("""
            SELECT source_application AS name, COUNT(*) AS n FROM clipboard_items
            WHERE source_application IS NOT NULL AND source_application != ''
            GROUP BY source_application ORDER BY n DESC, name LIMIT ?
            """, [limit])) ?? []
        return rows.compactMap { $0.string("name") }
    }
}

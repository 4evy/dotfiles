package struct WorkerMetadata: Codable, Sendable {
  package struct FineGrainedEntry: Codable, Sendable {
    package let service: String
    package let tableName: String
    package let schemaType: Int
    package let supportsCoarse: Bool
    package let ddl: String

    package init(
      service: String, tableName: String, schemaType: Int, supportsCoarse: Bool, ddl: String
    ) {
      self.service = service
      self.tableName = tableName
      self.schemaType = schemaType
      self.supportsCoarse = supportsCoarse
      self.ddl = ddl
    }
  }

  package var compositionParents: [String: String] = [:]
  package var fineGrained: [FineGrainedEntry] = []

  package init() {}
}

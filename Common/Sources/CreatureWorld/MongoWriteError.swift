import MongoKitten

/// Keep the server's diagnostic codes without exposing raw database messages or session IDs.
struct MongoWriteError: Error, Equatable {
    let writeCode: Int?
    let concernCode: Int?

    static func checkWrite(_ reply: UpdateReply) throws {
        // A command can succeed while the write itself failed. Never acknowledge
        // a renewal or recovery when MongoDB did not confirm the write.
        guard reply.ok == 1, reply.writeErrors?.isEmpty != false, reply.writeConcernError == nil
        else {
            throw MongoWriteError(
                writeCode: reply.writeErrors?.first?.code,
                concernCode: reply.writeConcernError?.code)
        }
    }

}

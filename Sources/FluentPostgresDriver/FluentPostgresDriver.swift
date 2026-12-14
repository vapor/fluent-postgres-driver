import AsyncKit
import FluentKit
import Logging
import NIOCore
import PostgresKit

struct _FluentPostgresDriver<E: PostgresJSONEncoder, D: PostgresJSONDecoder>: DatabaseDriver {
    let pool: PostgresConnectionPool
    let encodingContext: PostgresEncodingContext<E>
    let decodingContext: PostgresDecodingContext<D>
    let sqlLogLevel: Logger.Level

    func makeDatabase(with context: DatabaseContext) -> any Database {
        _FluentPostgresDatabase(
            database: self.pool
                .database(logger: context.logger, on: context.eventLoop)
                .sql(encodingContext: self.encodingContext, decodingContext: self.decodingContext, queryLogLevel: self.sqlLogLevel),
            context: context,
            encodingContext: self.encodingContext,
            decodingContext: self.decodingContext,
            inTransaction: false
        )
    }

    func shutdown() {
        try? self.pool.syncShutdownGracefully()
    }

    func shutdownAsync() async {
        try? await self.pool.shutdownAsync()
    }
}

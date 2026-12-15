import FluentKit
@testable import FluentPostgresDriver
import Foundation
import Logging
import NIOCore
import NIOPosix
import PostgresKit
import Testing

extension AllSuites {
    @Suite struct PipelineTests {
        final class Item: Model, @unchecked Sendable {
            static let schema = "fluent_pipeline_items"
            @ID var id: UUID?
            @Field(key: "number") var number: Int
            init() {}
            init(_ number: Int) { self.number = number }
        }

        @Test func concurrentCreatesAndTransactionIsolation() async throws {
            let loop = MultiThreadedEventLoopGroup.singleton.next()
            let databases = Databases(threadPool: .singleton, on: loop)
            let config = DatabaseConfigurationFactory.testPostgres(subconfig: "A", pipelineDepth: 8).make()
            let driver = try #require(config.makeDriver(for: databases) as? _FluentPostgresDriver<JSONEncoder, JSONDecoder>)
            let context = DatabaseContext(configuration: config, logger: Logger(label: "test.pipeline"), eventLoop: loop)
            let db = driver.makeDatabase(with: context)
            let other = driver.makeDatabase(with: context)
            do {
                try await db.schema(Item.schema).id().field("number", .int, .required).create()
                do {
                    let created = try await loop.submit {
                        (0..<24).map { i -> EventLoopFuture<Void> in Item(i).create(on: db) }
                    }.get()
                    try await EventLoopFuture.whenAllSucceed(created, on: loop).get()
                    let metrics = try await driver.pool.pipelineMetrics(on: loop).get()
                    #expect(metrics?.peakSharedSlots == 8)

                    enum Rollback: Error { case requested }
                    let started = loop.makePromise(of: Void.self)
                    let release = loop.makePromise(of: Void.self)
                    let transaction = Task<Void, any Error> {
                        do {
                            try await db.transaction { transaction in
                                try await Item(99).create(on: transaction)
                                started.succeed(())
                                try await release.futureResult.get()
                                throw Rollback.requested
                            }
                        } catch {
                            if !(error is Rollback) { started.fail(error) }
                            throw error
                        }
                    }
                    try await started.futureResult.get()
                    let outside: EventLoopFuture<Int> = Item.query(on: other).count()
                    let snapshot = try await driver.pool.pipelineMetrics(on: loop).get()
                    #expect(snapshot?.exclusiveConnections == 1)
                    #expect(snapshot?.waitingRequests == 1)
                    release.succeed(())
                    await #expect(throws: Rollback.self) { try await transaction.value }
                    #expect(try await outside.get() == 24)
                    let item = try #require(try await Item.query(on: db).filter(\.$number == 0).first())
                    item.number = 100
                    try await item.update(on: db)
                    try await item.delete(on: db)
                    #expect(try await Item.query(on: db).count() == 23)
                } catch {
                    try? await db.schema(Item.schema).delete()
                    throw error
                }
                try await db.schema(Item.schema).delete()
            } catch {
                await driver.shutdownAsync()
                await databases.shutdownAsync()
                throw error
            }
            await driver.shutdownAsync()
            await databases.shutdownAsync()
        }
    }
}

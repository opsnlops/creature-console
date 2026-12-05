import Common
import Foundation
import OSLog

enum CacheError: Error, CustomStringConvertible {
    case noDataForCreature

    var description: String {
        switch self {
        case .noDataForCreature:
            return "No data available for the specified creature."
        }
    }
}

struct CreatureHealthCacheState: Sendable {
    let motorSensorCache: [CreatureIdentifier: [MotorSensorReport]]
    let dynamixelSensorCache: [CreatureIdentifier: [DynamixelSensorReport]]
    let boardSensorCache: [CreatureIdentifier: [BoardSensorReport]]
    /// The computer each creature's controller runs on, kept apart from its board.
    let hostSensorCache: [CreatureIdentifier: [HostSensorReport]]

    static let empty = CreatureHealthCacheState(
        motorSensorCache: [:], dynamixelSensorCache: [:], boardSensorCache: [:],
        hostSensorCache: [:])
}

actor CreatureHealthCache {
    static let shared = CreatureHealthCache()

    private var motorSensorCache: [CreatureIdentifier: [MotorSensorReport]] = [:]
    private var dynamixelSensorCache: [CreatureIdentifier: [DynamixelSensorReport]] = [:]
    private var boardSensorCache: [CreatureIdentifier: [BoardSensorReport]] = [:]
    private var hostSensorCache: [CreatureIdentifier: [HostSensorReport]] = [:]

    private let maxSensorCount = 1000

    private let logger = Logger(
        subsystem: "io.opsnlops.CreatureConsole", category: "CreatureHealthCache")

    /// Sensor reports arrive at 5Hz per family, so logging each one drowns the console.
    /// Instead, log every `logSampleInterval`th report per family (and the first, so it's
    /// obvious when data starts flowing).
    private let logSampleInterval = 100
    private var motorReportCount = 0
    private var dynamixelReportCount = 0
    private var boardReportCount = 0
    private var hostReportCount = 0

    // Broadcasting AsyncStream for UI updates
    private var subscribers: [UUID: AsyncStream<CreatureHealthCacheState>.Continuation] = [:]

    var stateUpdates: AsyncStream<CreatureHealthCacheState> {
        // Snapshot stream: each yield carries the full cache, so buffering more than the
        // newest snapshot just pins stale copies of large sensor arrays in memory.
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let id = UUID()
            subscribers[id] = continuation

            // Send current state immediately to new subscriber
            continuation.yield(getCurrentState())

            continuation.onTermination = { @Sendable _ in
                Task { [id] in
                    await self.removeSubscriber(id)
                }
            }
        }
    }

    private func removeSubscriber(_ id: UUID) {
        subscribers.removeValue(forKey: id)
    }

    func getCurrentState() -> CreatureHealthCacheState {
        CreatureHealthCacheState(
            motorSensorCache: motorSensorCache,
            dynamixelSensorCache: dynamixelSensorCache,
            boardSensorCache: boardSensorCache,
            hostSensorCache: hostSensorCache
        )
    }

    // Don't make more than one by accident
    private init() {}

    // Add a new MotorSensorData for a Creature
    func addMotorSensorData(
        _ sensorData: MotorSensorReport, forCreature creatureId: CreatureIdentifier
    ) {
        motorReportCount += 1
        if motorReportCount % logSampleInterval == 1 {
            logger.debug(
                "Motor sensor report #\(self.motorReportCount) (creature \(creatureId), logging 1 in \(self.logSampleInterval))"
            )
        }
        var updatedCache = motorSensorCache[creatureId, default: []]
        updatedCache.append(sensorData)

        // Trim to keep only the most recent sensor data points
        if updatedCache.count > maxSensorCount {
            updatedCache.removeFirst()
        }

        motorSensorCache[creatureId] = updatedCache
        publishState()
    }

    // Add a new DynamixelSensorData for a Creature
    func addDynamixelSensorData(
        _ sensorData: DynamixelSensorReport, forCreature creatureId: CreatureIdentifier
    ) {
        dynamixelReportCount += 1
        if dynamixelReportCount % logSampleInterval == 1 {
            logger.debug(
                "Dynamixel sensor report #\(self.dynamixelReportCount) (creature \(creatureId), logging 1 in \(self.logSampleInterval))"
            )
        }
        var updatedCache = dynamixelSensorCache[creatureId, default: []]
        updatedCache.append(sensorData)

        // Trim to keep only the most recent sensor data points
        if updatedCache.count > maxSensorCount {
            updatedCache.removeFirst()
        }

        dynamixelSensorCache[creatureId] = updatedCache
        publishState()
    }

    private func publishState() {
        let currentState = getCurrentState()
        // Broadcast to all active subscribers
        for continuation in subscribers.values {
            continuation.yield(currentState)
        }
    }

    // Add a new BoardSensorData for a Creature
    func addBoardSensorData(
        _ sensorData: BoardSensorReport, forCreature creatureId: CreatureIdentifier
    ) {
        boardReportCount += 1
        if boardReportCount % logSampleInterval == 1 {
            logger.debug(
                "Board sensor report #\(self.boardReportCount) (creature \(creatureId), logging 1 in \(self.logSampleInterval))"
            )
        }
        var updatedCache = boardSensorCache[creatureId, default: []]
        updatedCache.append(sensorData)

        // Trim to keep only the most recent sensor data points
        if updatedCache.count > maxSensorCount {
            updatedCache.removeFirst()
        }

        boardSensorCache[creatureId] = updatedCache
        publishState()
    }

    /// Add a report from the computer a creature's controller runs on. These arrive about
    /// every two seconds, so `maxSensorCount` keeps a little over half an hour of history.
    func addHostSensorData(
        _ sensorData: HostSensorReport, forCreature creatureId: CreatureIdentifier
    ) {
        hostReportCount += 1
        if hostReportCount % logSampleInterval == 1 {
            logger.debug(
                "Host sensor report #\(self.hostReportCount) (creature \(creatureId), logging 1 in \(self.logSampleInterval))"
            )
        }
        var updatedCache = hostSensorCache[creatureId, default: []]
        updatedCache.append(sensorData)

        // Trim to keep only the most recent sensor data points
        if updatedCache.count > maxSensorCount {
            updatedCache.removeFirst()
        }

        hostSensorCache[creatureId] = updatedCache
        publishState()
    }

    // Get the most recent MotorSensorData for a Creature
    func latestMotorSensorData(forCreature creatureId: CreatureIdentifier) -> Result<
        MotorSensorReport, CacheError
    > {
        if let latestData = motorSensorCache[creatureId]?.last {
            return .success(latestData)
        } else {
            return .failure(.noDataForCreature)
        }
    }

    // Get all MotorSensorData for a Creature, sorted by time
    func allMotorSensorData(forCreature creatureId: CreatureIdentifier) -> Result<
        [MotorSensorReport], CacheError
    > {
        if let sensorData = motorSensorCache[creatureId], !sensorData.isEmpty {
            return .success(sensorData.sorted(by: { $0.timestamp < $1.timestamp }))
        } else {
            return .failure(.noDataForCreature)
        }
    }

    // Get the most recent DynamixelSensorData for a Creature
    func latestDynamixelSensorData(forCreature creatureId: CreatureIdentifier) -> Result<
        DynamixelSensorReport, CacheError
    > {
        if let latestData = dynamixelSensorCache[creatureId]?.last {
            return .success(latestData)
        } else {
            return .failure(.noDataForCreature)
        }
    }

    // Get all DynamixelSensorData for a Creature, sorted by time
    func allDynamixelSensorData(forCreature creatureId: CreatureIdentifier) -> Result<
        [DynamixelSensorReport], CacheError
    > {
        if let sensorData = dynamixelSensorCache[creatureId], !sensorData.isEmpty {
            return .success(sensorData.sorted(by: { $0.timestamp < $1.timestamp }))
        } else {
            return .failure(.noDataForCreature)
        }
    }

    // Get the most recent BoardSensorData for a Creature
    func latestBoardSensorData(forCreature creatureId: CreatureIdentifier) -> Result<
        BoardSensorReport, CacheError
    > {
        if let latestData = boardSensorCache[creatureId]?.last {
            return .success(latestData)
        } else {
            return .failure(.noDataForCreature)
        }
    }

    // Get all BoardSensorData for a Creature, sorted by time
    func allBoardSensorData(forCreature creatureId: CreatureIdentifier) -> Result<
        [BoardSensorReport], CacheError
    > {
        if let sensorData = boardSensorCache[creatureId], !sensorData.isEmpty {
            return .success(sensorData.sorted(by: { $0.timestamp < $1.timestamp }))
        } else {
            return .failure(.noDataForCreature)
        }
    }
}

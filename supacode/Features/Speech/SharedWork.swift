import Foundation

/// Runs one piece of work per key for everyone who asks for it meanwhile, and cancels it when
/// nobody waits any more.
actor SharedWork<Value: Sendable> {
  private struct Running {
    let id = UUID()
    let task: Task<Value?, Never>
    var waiting = 1
  }

  private var running: [String: Running] = [:]

  func value(_ key: String, _ work: @escaping @Sendable () async -> Value?) async -> Value? {
    let current = join(key) ?? start(key, work)
    let value = await withTaskCancellationHandler {
      await current.task.value
    } onCancel: {
      Task { await self.leave(key, current.id) }
    }
    if running[key]?.id == current.id { running[key] = nil }
    return value
  }

  private func join(_ key: String) -> Running? {
    guard var current = running[key] else { return nil }
    current.waiting += 1
    running[key] = current
    return current
  }

  private func start(_ key: String, _ work: @escaping @Sendable () async -> Value?) -> Running {
    let current = Running(task: Task { await work() })
    running[key] = current
    return current
  }

  private func leave(_ key: String, _ id: UUID) {
    guard var current = running[key], current.id == id else { return }
    current.waiting -= 1
    running[key] = current.waiting > 0 ? current : nil
    if current.waiting == 0 { current.task.cancel() }
  }
}

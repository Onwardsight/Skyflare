// SPDX-FileCopyrightText: 2026 OnwardSight
// SPDX-License-Identifier: GPL-3.0-only

import Foundation

/// The 12-step onboarding flow. Raw values are persisted so a quit resumes on the same page.
enum OnboardingStep: String, CaseIterable, Codable, Sendable {
  case welcome, permissions, shortcut, account, microphone
  case expenseForm, scheduleMeeting, podcastTrim, removeDuplicates
  case finish, openingLauncher, complete

  static let storageKey = "skyflare.onboarding.step"

  static let visibleSteps = allCases.filter { ![.expenseForm, .scheduleMeeting, .podcastTrim, .removeDuplicates].contains($0) }
  var index: Int { Self.visibleSteps.firstIndex(of: self) ?? 0 }
  var next: OnboardingStep? {
    let all = Self.visibleSteps
    return all.indices.contains(index + 1) ? all[index + 1] : nil
  }
  var previous: OnboardingStep? {
    let all = Self.visibleSteps
    return index > 0 ? all[index - 1] : nil
  }
  /// Only the welcome page is reachable before the two macOS permissions are granted.
  var requiresPermissions: Bool { self != .welcome && self != .permissions }
  /// The four practice pages stay in the project for historical reference, but are hidden
  /// from the visible onboarding flow and skipped by next/previous navigation.
  static let practiceSteps: [OnboardingStep] = [
    .expenseForm, .scheduleMeeting, .podcastTrim, .removeDuplicates,
  ]

  /// Landing step for a persisted onboarding position. Practice steps resume at the finish
  /// page; the launcher/complete tail also lands on finish; any permission-bound step falls
  /// back to the permission page when access is missing.
  static func restoredStep(savedRaw: String?, permissionsReady: Bool, finished: Bool) -> OnboardingStep {
    if finished { return .permissions }
    guard let raw = savedRaw, let saved = OnboardingStep(rawValue: raw) else { return .welcome }
    var target = saved
    if practiceSteps.contains(target) { target = .finish }
    if target == .complete || target == .openingLauncher { target = .finish }
    if target.requiresPermissions && !permissionsReady { target = .permissions }
    return target
  }
}

// MARK: - Expense form

struct ExpenseDraft: Equatable, Sendable {
  enum Field: String, CaseIterable, Sendable {
    case month, day, year, text, quantity, amount
  }
  var month = "", day = "", year = "", text = "", quantity = "", amount = ""

  /// Whole numbers or comma-grouped thousands, optional 1-2 decimals (teardown regex).
  static let amountExpression = "^(?:[0-9]+|[0-9]{1,3}(?:,[0-9]{3})+)(?:\\.[0-9]{1,2})?$"

  static func parseGroupedNumber(_ raw: String) -> Decimal? {
    let cleaned = raw.replacingOccurrences(of: ",", with: "")
    return Decimal(string: cleaned, locale: Locale(identifier: "en_US_POSIX"))
  }

  /// Per-field validation. Empty fields report the required message; format errors use the
  /// teardown copy. A day only becomes a date error once month and year are both valid.
  func errors() -> [Field: String] {
    var result: [Field: String] = [:]
    func trimmed(_ field: Field) -> String {
      switch field {
      case .month: return month.trimmingCharacters(in: .whitespacesAndNewlines)
      case .day: return day.trimmingCharacters(in: .whitespacesAndNewlines)
      case .year: return year.trimmingCharacters(in: .whitespacesAndNewlines)
      case .text: return text.trimmingCharacters(in: .whitespacesAndNewlines)
      case .quantity: return quantity.trimmingCharacters(in: .whitespacesAndNewlines)
      case .amount: return amount.trimmingCharacters(in: .whitespacesAndNewlines)
      }
    }
    for field in Field.allCases where trimmed(field).isEmpty {
      result[field] = "This field is required."
    }
    if result[.month] == nil {
      guard let value = Int(trimmed(.month)), (1...12).contains(value) else {
        result[.month] = "Enter a valid month."
        // Fill remaining numeric checks independently.
        return finishingErrors(result, trimmed: trimmed)
      }
    }
    return finishingErrors(result, trimmed: trimmed)
  }

  private func finishingErrors(
    _ initial: [Field: String], trimmed: (Field) -> String
  ) -> [Field: String] {
    var result = initial
    var monthValue: Int?
    var yearValue: Int?
    if result[.month] == nil, let value = Int(trimmed(.month)) { monthValue = value }
    if result[.year] == nil {
      let raw = trimmed(.year)
      if raw.count == 4, let value = Int(raw), (1900...2100).contains(value) {
        yearValue = value
      } else {
        result[.year] = "Enter a valid year."
      }
    }
    if result[.day] == nil {
      let raw = trimmed(.day)
      if let value = Int(raw), (1...31).contains(value) {
        if let monthValue, let yearValue {
          let calendar = Calendar(identifier: .gregorian)
          let first = calendar.date(from: DateComponents(year: yearValue, month: monthValue, day: 1))
          let range = first.flatMap { calendar.range(of: .day, in: .month, for: $0) }
          if range?.contains(value) != true { result[.day] = "Enter a valid date." }
        }
      } else {
        result[.day] = "Enter a valid day."
      }
    }
    if result[.quantity] == nil {
      let raw = trimmed(.quantity)
      if let value = Int(raw), value > 0, raw.allSatisfy({ $0.isNumber }) {
        // valid positive whole number
      } else {
        result[.quantity] = "Enter a positive whole number."
      }
    }
    if result[.amount] == nil {
      let raw = trimmed(.amount)
      let regex = try? NSRegularExpression(pattern: Self.amountExpression)
      let range = NSRange(raw.startIndex..., in: raw)
      let matches = regex?.firstMatch(in: raw, range: range) != nil
      let positive = Self.parseGroupedNumber(raw).map { $0 > 0 } ?? false
      if !matches || !positive { result[.amount] = "Enter a valid amount." }
    }
    return result
  }

  static let fieldOrder: [Field] = [.month, .day, .year, .text, .quantity, .amount]

  /// Number of non-empty required fields (teardown progress: "N of M required fields complete").
  static func requiredFieldsComplete(items: [ExpenseDraft]) -> (complete: Int, total: Int) {
    let total = items.count * fieldOrder.count
    var complete = 0
    for item in items {
      for field in fieldOrder {
        let raw: String
        switch field {
        case .month: raw = item.month
        case .day: raw = item.day
        case .year: raw = item.year
        case .text: raw = item.text
        case .quantity: raw = item.quantity
        case .amount: raw = item.amount
        }
        if !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { complete += 1 }
      }
    }
    return (complete, total)
  }

  static func allValid(_ items: [ExpenseDraft]) -> Bool {
    !items.isEmpty && items.allSatisfy { $0.errors().isEmpty }
  }
}

// MARK: - Schedule meeting

struct PracticeCalendarEvent: Equatable, Identifiable, Sendable {
  let id: String
  let owner: String
  let name: String
  let startSlot: Int
  let length: Int
  func occupies(_ slot: Int) -> Bool { slot >= startSlot && slot < startSlot + length }
}

struct PracticeCalendarDay: Equatable, Sendable {
  let name: String
  let events: [PracticeCalendarEvent]
}

enum CalendarVariant: String, CaseIterable, Sendable {
  case firstDay, nextDay, nextDayScroll

  var title: String {
    switch self {
    case .firstDay: return "Today works"
    case .nextDay: return "Look at tomorrow"
    case .nextDayScroll: return "Scroll to the afternoon"
    }
  }
  var pickerTitle: String {
    switch self {
    case .firstDay: return "Today"
    case .nextDay: return "Tomorrow"
    case .nextDayScroll: return "Scroll"
    }
  }
}

struct CalendarPracticeModel: Equatable, Sendable {
  let variant: CalendarVariant
  let days: [PracticeCalendarDay]
  let startMinute: Int = 9 * 60
  let endMinute: Int = 18 * 60
  let slotMinutes: Int = 30
  /// The unique common free slot (all attendees free) per variant.
  let targetDay: Int
  let targetSlot: Int
  let owners: [String]

  var slotCount: Int { (endMinute - startMinute) / slotMinutes }

  func timeLabel(for slot: Int) -> String {
    let minutes = startMinute + slot * slotMinutes
    return String(format: "%02d:%02d", minutes / 60, minutes % 60)
  }

  func busyEvents(day: Int, slot: Int) -> [PracticeCalendarEvent] {
    guard days.indices.contains(day) else { return [] }
    return days[day].events.filter { $0.occupies(slot) }.sorted { $0.owner < $1.owner }
  }

  func isEveryoneFree(day: Int, slot: Int) -> Bool {
    guard days.indices.contains(day), (0..<slotCount).contains(slot) else { return false }
    let dayEvents = days[day].events
    // Everyone is free when every owner has zero overlapping events in this slot.
    for owner in owners where dayEvents.contains(where: { $0.owner == owner && $0.occupies(slot) }) {
      return false
    }
    return true
  }

  func freeSlots(day: Int) -> [Int] {
    (0..<slotCount).filter { isEveryoneFree(day: day, slot: $0) }
  }

  func isSolved(day: Int, slot: Int) -> Bool {
    isEveryoneFree(day: day, slot: slot)
  }

  static func make(_ variant: CalendarVariant) -> CalendarPracticeModel {
    let owners = ["You", "Maya", "Theo"]
    let busy: (String, String, Int, Int) -> [PracticeCalendarEvent] = { owner, name, start, length in
      [PracticeCalendarEvent(
        id: "\(owner)-\(name)-\(start)", owner: owner, name: name, startSlot: start, length: length)]
    }
    var days: [PracticeCalendarDay] = []
    let dayNames = ["Today", "Tomorrow", "Thursday"]
    let targetDay: Int
    let targetSlot: Int
    switch variant {
    case .firstDay: targetDay = 0; targetSlot = 8
    case .nextDay: targetDay = 1; targetSlot = 6
    case .nextDayScroll: targetDay = 2; targetSlot = 15
    }
    let slotCount = 18
    for dayIndex in 0..<3 {
      var events: [PracticeCalendarEvent] = []
      if dayIndex == targetDay {
        // Every owner is busy all day except exactly one shared 30-minute slot.
        for (ownerIndex, owner) in owners.enumerated() {
          let morning = ownerIndex == 2 ? "The Screening Room" : "Morning focus"
          let afternoon = ownerIndex == 1 ? "Client calls" : "Afternoon deep work"
          if targetSlot > 0 { events += busy(owner, morning, 0, targetSlot) }
          if targetSlot + 1 < slotCount {
            events += busy(owner, afternoon, targetSlot + 1, slotCount - targetSlot - 1)
          }
        }
        // A couple of overlapping meetings inside busy blocks for a realistic calendar.
        events += busy("Maya", "Design review", 1, 2)
        events += busy("Theo", "Budget sync", min(targetSlot + 1, slotCount - 1), 1)
      } else {
        events = fullyBusy(owners: owners, day: dayIndex)
      }
      days.append(PracticeCalendarDay(name: dayNames[dayIndex], events: events))
    }
    return CalendarPracticeModel(
      variant: variant, days: days, targetDay: targetDay, targetSlot: targetSlot, owners: owners)
  }

  private static func fullyBusy(owners: [String], day: Int) -> [PracticeCalendarEvent] {
    owners.enumerated().map { index, owner in
      PracticeCalendarEvent(
        id: "\(owner)-all-day-\(day)", owner: owner,
        name: index == 2 ? "The Screening Room" : "Offsite", startSlot: 0, length: 18)
    }
  }
}

// MARK: - Podcast trim

struct PodcastTrimModel: Equatable, Sendable {
  var duration: TimeInterval
  let speechStart: TimeInterval
  let speechEnd: TimeInterval
  let tolerance: TimeInterval
  var start: TimeInterval
  var end: TimeInterval

  enum Outcome: Equatable, Sendable {
    case notTrimmed
    case cutsSpeech
    case solved
  }

  init(duration: TimeInterval = 12.242, speechStart: TimeInterval = 3.02, speechEnd: TimeInterval = 9.16) {
    self.duration = duration
    self.speechStart = speechStart
    self.speechEnd = speechEnd
    self.tolerance = 0.55
    self.start = 0
    self.end = duration
  }

  var rangeLength: TimeInterval { end - start }
  var isRangeValid: Bool { start >= 0 && end <= duration && rangeLength >= 1 }

  func outcome() -> Outcome {
    if start > speechStart + tolerance || end < speechEnd - tolerance { return .cutsSpeech }
    if start >= speechStart - tolerance && end <= speechEnd + tolerance { return .solved }
    return .notTrimmed
  }
  func isSolved() -> Bool { outcome() == .solved }
}

// MARK: - Remove duplicates ledger

struct LedgerRow: Equatable, Identifiable, Sendable {
  let id: String
  let date: String
  let merchant: String
  let amount: String
}

struct LedgerPracticeModel: Equatable, Sendable {
  let rows: [LedgerRow]
  /// Rows that are extra copies of a charge and must be removed; exactly one copy stays.
  let removalIDs: Set<String>
  let keepOneHints: [String: String]

  var uniqueIDs: Set<String> { Set(rows.map(\.id)).subtracting(removalIDs) }

  func missing(selected: Set<String>) -> Set<String> { removalIDs.subtracting(selected) }
  func wronglySelected(selected: Set<String>) -> Set<String> { selected.subtracting(removalIDs) }
  func isSolved(selected: Set<String>) -> Bool {
    missing(selected: selected).isEmpty && wronglySelected(selected: selected).isEmpty
  }
  func hint(selected: Set<String>) -> String? {
    guard let id = selected.first(where: { removalIDs.contains($0) }) else { return nil }
    return keepOneHints[id]
  }

  static let standard: LedgerPracticeModel = {
    let rows = [
      LedgerRow(id: "tw-cafe-1", date: "Dec 18", merchant: "Blue Bottle Coffee", amount: "$6.50"),
      LedgerRow(id: "tw-cafe-2", date: "Dec 18", merchant: "Blue Bottle Coffee", amount: "$6.50"),
      LedgerRow(id: "tw-taxi", date: "Dec 19", merchant: "SFO Taxi", amount: "$42.00"),
      LedgerRow(id: "tw-cinema-1", date: "Dec 19", merchant: "The Screening Room", amount: "$28.00"),
      LedgerRow(id: "tw-cinema-2", date: "Dec 19", merchant: "The Screening Room", amount: "$28.00"),
      LedgerRow(id: "tw-hotel-1", date: "Dec 20", merchant: "Hotel Union Square", amount: "$189.00"),
      LedgerRow(id: "tw-hotel-2", date: "Dec 20", merchant: "Hotel Union Square", amount: "$189.00"),
    ]
    let removals: Set<String> = ["tw-cafe-2", "tw-cinema-2", "tw-hotel-2"]
    return LedgerPracticeModel(
      rows: rows, removalIDs: removals,
      keepOneHints: [
        "tw-cafe-2": "Keep one copy of Blue Bottle Coffee.",
        "tw-cinema-2": "Keep one copy of The Screening Room.",
        "tw-hotel-2": "Keep one copy of Hotel Union Square.",
      ])
  }()
}

// MARK: - Account step

enum OnboardingAccountState: String, CaseIterable, Equatable, Sendable {
  case signedOut, signingIn, checking, verified, unavailable

  /// User-facing badge label; the raw value stays stable for persistence and tests.
  var badgeTitle: String {
    switch self {
    case .signedOut: return "未启用"
    case .signingIn: return "保存中"
    case .checking: return "检查中"
    case .verified: return "已验证"
    case .unavailable: return "未通过"
    }
  }

  static var allCasesForTest: [OnboardingAccountState] { allCases }
}

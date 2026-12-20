// SPDX-FileCopyrightText: 2026 OnwardSight
// SPDX-License-Identifier: GPL-3.0-only

import SwiftUI
import AppKit
import AVFoundation

struct PracticeBanner: View {
  let instruction: String
  var caption: String? = nil
  var body: some View {
    HStack(spacing: 10) {
      Image(systemName: "sparkles")
        .font(.system(size: 12, weight: .semibold))
        .foregroundStyle(Color(red: 0.55, green: 0.76, blue: 1))
      VStack(alignment: .leading, spacing: 1) {
        Text(instruction)
          .font(.system(size: 14, weight: .semibold))
          .foregroundStyle(.white)
        if let caption {
          Text(caption)
            .font(.system(size: 11))
            .foregroundStyle(.white.opacity(0.56))
        }
      }
      Spacer(minLength: 6)
    }
    .padding(.horizontal, 14).padding(.vertical, 9)
    .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: 14, style: .continuous)
        .strokeBorder(.white.opacity(0.12), lineWidth: 1))
  }
}

private let practiceGreen = Color(red: 0.6, green: 0.95, blue: 0.72)
private let practiceWarning = Color(red: 1, green: 0.72, blue: 0.5)

// MARK: - 1. Expense form

struct ExpenseFormPracticeView: View {
  @Binding var done: Bool
  @State private var items = [ExpenseDraft(), ExpenseDraft()]
  @State private var errors: [Int: [ExpenseDraft.Field: String]] = [:]
  @State private var submitted = false

  var body: some View {
    VStack(spacing: 10) {
      PracticeBanner(
        instruction: "Fill out the expense form",
        caption: "Trip expenses.csv · Thank you for visiting! · San Francisco, CA")
      ScrollView {
        VStack(spacing: 12) {
          ForEach(items.indices, id: \.self) { index in receiptCard(index) }
        }
        .padding(.vertical, 4).padding(.horizontal, 4)
      }
      HStack(spacing: 12) {
        Text("\(progress.complete) of \(progress.total) required fields complete")
          .font(.system(size: 12))
          .foregroundStyle(.white.opacity(0.64))
        Spacer()
        Button(submitted ? "Submitted" : "Submit expense report") { submit() }
          .buttonStyle(OnboardingButtonStyle(prominent: true))
          .disabled(submitted)
      }
      if submitted {
        Label("Expense report submitted", systemImage: "checkmark.circle.fill")
          .font(.system(size: 13, weight: .semibold))
          .foregroundStyle(practiceGreen)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
    .onAppear { done = submitted }
  }

  private var progress: (complete: Int, total: Int) {
    ExpenseDraft.requiredFieldsComplete(items: items)
  }

  private func receiptCard(_ index: Int) -> some View {
    VStack(spacing: 8) {
      HStack(spacing: 8) {
        Text("Receipt \(index + 1)")
          .font(.system(size: 12, weight: .bold, design: .monospaced))
          .foregroundStyle(.black.opacity(0.78))
        Spacer()
        Image(systemName: "cup.and.saucer.fill")
          .font(.system(size: 12))
          .foregroundStyle(.black.opacity(0.45))
      }
      Rectangle()
        .fill(Color.black.opacity(0.07))
        .frame(height: 1)
        .overlay(
          Rectangle().stroke(Color.black.opacity(0.16), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
        )
      HStack(alignment: .top, spacing: 8) {
        field(index, .month, placeholder: "MM", title: "Month", width: 46)
        field(index, .day, placeholder: "DD", title: "Day", width: 46)
        field(index, .year, placeholder: "YYYY", title: "Year", width: 64)
        field(index, .text, placeholder: "Description", title: "Description", width: nil)
      }
      HStack(alignment: .top, spacing: 8) {
        field(index, .quantity, placeholder: "1", title: "Qty", width: 52)
        field(index, .amount, placeholder: "0.00", title: "Amount", width: 120)
        Spacer(minLength: 0)
      }
    }
    .padding(14)
    .background(
      Color(red: 0.965, green: 0.945, blue: 0.90),
      in: RoundedRectangle(cornerRadius: 16, style: .continuous)
    )
    .overlay(
      RoundedRectangle(cornerRadius: 16, style: .continuous)
        .strokeBorder(Color.black.opacity(0.09), lineWidth: 1))
    .shadow(color: .black.opacity(0.18), radius: 10, y: 4)
    .environment(\.colorScheme, .light)
  }

  @ViewBuilder
  private func field(
    _ index: Int, _ field: ExpenseDraft.Field, placeholder: String, title: String, width: CGFloat?
  ) -> some View {
    let hasError = errors[index]?[field] != nil
    VStack(alignment: .leading, spacing: 2) {
      Text(title)
        .font(.system(size: 9, weight: .semibold, design: .monospaced))
        .foregroundStyle(.black.opacity(0.5))
      TextField(placeholder, text: binding(index, field))
        .textFieldStyle(.plain)
        .font(.system(size: 12, design: .monospaced))
        .foregroundStyle(.black)
        .padding(.horizontal, 6).padding(.vertical, 5)
        .frame(maxWidth: width == nil ? .infinity : nil)
        .background(Color.white.opacity(0.88), in: RoundedRectangle(cornerRadius: 5))
        .overlay(
          RoundedRectangle(cornerRadius: 5)
            .strokeBorder(
              hasError ? Color.red.opacity(0.75) : Color.black.opacity(0.14), lineWidth: 1))
      if let message = errors[index]?[field] {
        Text(message)
          .font(.system(size: 9))
          .foregroundStyle(Color.red)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
    .frame(width: width, alignment: .leading)
  }

  private func read(_ item: ExpenseDraft, _ field: ExpenseDraft.Field) -> String {
    switch field {
    case .month: return item.month
    case .day: return item.day
    case .year: return item.year
    case .text: return item.text
    case .quantity: return item.quantity
    case .amount: return item.amount
    }
  }
  private func write(_ index: Int, _ field: ExpenseDraft.Field, _ value: String) {
    switch field {
    case .month: items[index].month = value
    case .day: items[index].day = value
    case .year: items[index].year = value
    case .text: items[index].text = value
    case .quantity: items[index].quantity = value
    case .amount: items[index].amount = value
    }
  }
  private func binding(_ index: Int, _ field: ExpenseDraft.Field) -> Binding<String> {
    Binding(
      get: { index < items.count ? read(items[index], field) : "" },
      set: { newValue in
        guard index < items.count else { return }
        write(index, field, newValue)
        errors[index]?[field] = nil
        if errors[index]?.isEmpty == true { errors[index] = nil }
        submitted = false
        done = false
      })
  }

  private func submit() {
    var next: [Int: [ExpenseDraft.Field: String]] = [:]
    for (index, item) in items.enumerated() {
      let fieldErrors = item.errors()
      if !fieldErrors.isEmpty { next[index] = fieldErrors }
    }
    errors = next
    if next.isEmpty {
      submitted = true
      done = true
    } else {
      submitted = false
      done = false
    }
  }
}

// MARK: - 2. Schedule meeting

struct ScheduleMeetingPracticeView: View {
  @Binding var done: Bool
  @State private var variant: CalendarVariant = .firstDay
  @State private var model = CalendarPracticeModel.make(.firstDay)
  @State private var day = 0
  @State private var slot: Int?
  @State private var saved = false
  @State private var warning = ""

  var body: some View {
    VStack(spacing: 10) {
      PracticeBanner(
        instruction: "Schedule 30 minutes when we're all free",
        caption: "Three variants: today works, switch to tomorrow, or scroll to the afternoon")
      HStack(spacing: 12) {
        Picker("Calendar variant", selection: $variant) {
          ForEach(CalendarVariant.allCases, id: \.self) { Text($0.pickerTitle).tag($0) }
        }
        .pickerStyle(.segmented).labelsHidden().frame(width: 280)
        Spacer()
        Picker("Day", selection: $day) {
          ForEach(model.days.indices, id: \.self) { Text(model.days[$0].name).tag($0) }
        }
        .pickerStyle(.segmented).labelsHidden().frame(width: 270)
      }
      .onChange(of: variant) { _, newValue in
        model = CalendarPracticeModel.make(newValue)
        day = 0
        slot = nil
        saved = false
        warning = ""
        done = false
      }
      .onChange(of: day) { _, _ in
        slot = nil
        saved = false
        warning = ""
        done = false
      }
      ScrollView {
        LazyVStack(spacing: 5) {
          ForEach(0..<model.slotCount, id: \.self) { index in slotRow(index) }
        }
        .padding(.horizontal, 6).padding(.vertical, 4)
      }
      .frame(maxHeight: 232)
      .background(.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
      .overlay(
        RoundedRectangle(cornerRadius: 14, style: .continuous)
          .strokeBorder(.white.opacity(0.08), lineWidth: 1))
      HStack(spacing: 12) {
        Text(selectionText)
          .font(.system(size: 12))
          .foregroundStyle(.white.opacity(0.7))
        Spacer()
        Button(saved ? "Saved" : "Save") { save() }
          .buttonStyle(OnboardingButtonStyle(prominent: true))
          .disabled(slot == nil || saved)
      }
      if !warning.isEmpty {
        Text(warning)
          .font(.system(size: 12, weight: .medium))
          .foregroundStyle(practiceWarning)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
      if saved {
        Label("Meeting scheduled · everyone is free", systemImage: "checkmark.circle.fill")
          .font(.system(size: 13, weight: .semibold))
          .foregroundStyle(practiceGreen)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
    .onAppear { done = saved }
  }

  private var selectionText: String {
    guard let slot else { return "No time selected" }
    return "Selected: \(model.days[day].name) · \(model.timeLabel(for: slot))–\(model.timeLabel(for: slot + 1))"
  }

  private func slotRow(_ index: Int) -> some View {
    let free = model.isEveryoneFree(day: day, slot: index)
    let events = model.busyEvents(day: day, slot: index)
    let selected = slot == index
    return Button {
      slot = index
      saved = false
      warning = ""
      done = false
    } label: {
      HStack(spacing: 10) {
        Text("\(model.timeLabel(for: index))–\(model.timeLabel(for: index + 1))")
          .font(.system(size: 12, weight: .medium, design: .monospaced))
          .frame(width: 104, alignment: .leading)
          .foregroundStyle(.white.opacity(0.9))
        if free {
          Label("Everyone is free", systemImage: "checkmark.circle")
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(practiceGreen)
        } else {
          Text(events.map { "\($0.owner): \($0.name)" }.joined(separator: "  ·  "))
            .font(.system(size: 11))
            .foregroundStyle(.white.opacity(0.58))
            .lineLimit(1)
        }
        Spacer(minLength: 4)
        if selected {
          Image(systemName: "checkmark.circle.fill")
            .foregroundStyle(Color(red: 0.5, green: 0.74, blue: 1))
        }
      }
      .padding(.horizontal, 10)
      .frame(height: 31)
      .background(
        selected
          ? Color(red: 0.36, green: 0.62, blue: 0.98).opacity(0.3)
          : (free ? Color(red: 0.3, green: 0.75, blue: 0.45).opacity(0.1) : Color.white.opacity(0.04)),
        in: RoundedRectangle(cornerRadius: 8, style: .continuous)
      )
      .overlay(
        RoundedRectangle(cornerRadius: 8, style: .continuous)
          .strokeBorder(selected ? Color(red: 0.5, green: 0.74, blue: 1).opacity(0.8) : .clear, lineWidth: 1))
    }
    .buttonStyle(.plain)
  }

  private func save() {
    guard let slot else { return }
    if model.isSolved(day: day, slot: slot) {
      saved = true
      done = true
      warning = ""
    } else {
      saved = false
      done = false
      warning = "Not everyone is free at that time. Look for a slot with no meetings."
    }
  }
}

// MARK: - 3. Podcast trim

@MainActor final class PodcastAudioController: NSObject, ObservableObject {
  @Published var isAvailable = false
  @Published var isPlaying = false
  @Published var currentTime: TimeInterval = 0
  @Published var waveform: [CGFloat] = PodcastAudioController.synthetic
  private var player: AVAudioPlayer?
  private var timer: Timer?
  private var trimEnd: TimeInterval = 0

  static let synthetic: [CGFloat] = (0..<96).map { index in
    let speech = index >= 24 && index <= 72
    let wobble = abs(sin(Double(index) * 0.61)) * 0.55 + 0.25
    return CGFloat(speech ? wobble : 0.04)
  }

  override init() {
    super.init()
    guard let url = OnboardingMedia.url("DeadAir", "m4a") else { return }
    do {
      let player = try AVAudioPlayer(contentsOf: url)
      player.prepareToPlay()
      self.player = player
      trimEnd = player.duration
      isAvailable = true
      loadWaveform(url)
    } catch {
      isAvailable = false
    }
  }

  var duration: TimeInterval { player?.duration ?? 12.242 }

  private func loadWaveform(_ url: URL) {
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      var bars: [CGFloat] = []
      if let file = try? AVAudioFile(forReading: url),
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))
      {
        do {
          try file.read(into: buffer)
          if let data = buffer.floatChannelData?[0] {
            let frames = Int(buffer.frameLength)
            let bins = 96
            let perBin = max(1, frames / bins)
            for bin in 0..<bins {
              let start = bin * perBin
              let end = min(frames, start + perBin)
              var sum: Float = 0
              if end > start {
                for index in start..<end {
                  let value = data[index]
                  sum += value * value
                }
              }
              let rms = sqrt(sum / Float(max(1, end - start)))
              bars.append(CGFloat(min(1, rms * 4.4)))
            }
          }
        } catch {}
      }
      let result = bars.isEmpty ? Self.synthetic : bars
      DispatchQueue.main.async {
        self?.waveform = result
      }
    }
  }

  func toggle(start: TimeInterval, end: TimeInterval) {
    guard let player else { return }
    if player.isPlaying {
      pause()
      return
    }
    let lower = max(0, min(start, duration - 0.05))
    let upper = max(lower + 0.1, min(end, duration))
    trimEnd = upper
    if player.currentTime < lower || player.currentTime >= upper - 0.02 {
      player.currentTime = lower
    }
    player.currentTime = max(0, min(player.currentTime, duration - 0.05))
    player.play()
    isPlaying = true
    timer?.invalidate()
    let timer = Timer(timeInterval: 0.03, repeats: true) { [weak self] _ in
      Task { @MainActor in self?.tick() }
    }
    RunLoop.main.add(timer, forMode: .common)
    self.timer = timer
  }

  private func tick() {
    guard let player else { return }
    currentTime = player.currentTime
    if !player.isPlaying || currentTime >= trimEnd || currentTime >= duration - 0.01 {
      player.pause()
      isPlaying = false
      timer?.invalidate()
      timer = nil
      if currentTime >= trimEnd {
        let clamped = min(trimEnd, duration)
        currentTime = clamped
        player.currentTime = clamped
      }
    }
  }

  func pause() {
    player?.pause()
    isPlaying = false
    timer?.invalidate()
    timer = nil
    currentTime = player?.currentTime ?? currentTime
  }
  func stop() { pause() }
  deinit { timer?.invalidate() }
}

struct PodcastTrimPracticeView: View {
  @Binding var done: Bool
  @StateObject private var audio = PodcastAudioController()
  @State private var model = PodcastTrimModel()
  @State private var saved = false
  @State private var warning = ""

  var body: some View {
    VStack(spacing: 10) {
      PracticeBanner(
        instruction: "Trim the silence and save",
        caption: "Podcast rough cut.m4a · Trim the silent edges · Keep all the audio")
      HStack(spacing: 12) {
        Button {
          audio.toggle(start: model.start, end: model.end)
        } label: {
          Image(systemName: audio.isPlaying ? "pause.fill" : "play.fill")
            .frame(width: 34, height: 34)
        }
        .buttonStyle(OnboardingButtonStyle(prominent: true))
        .disabled(!audio.isAvailable)
        .accessibilityLabel(audio.isPlaying ? "Pause audio" : "Play audio")
        VStack(alignment: .leading, spacing: 2) {
          Text(audio.isAvailable ? "Podcast rough cut.m4a" : "Playback unavailable")
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.white)
          Text(String(format: "%.1fs / %.1fs", audio.currentTime, audio.duration))
            .font(.system(size: 11, design: .monospaced))
            .foregroundStyle(.white.opacity(0.6))
        }
        Spacer()
        Text(String(format: "Trimmed length %.1fs", model.rangeLength))
          .font(.system(size: 12))
          .foregroundStyle(.white.opacity(0.66))
      }
      waveformPanel
        .frame(height: 176)
      HStack(spacing: 12) {
        Text(String(format: "Start %.1fs", model.start))
          .font(.system(size: 11, design: .monospaced)).foregroundStyle(.white.opacity(0.62))
        Text(String(format: "End %.1fs", model.end))
          .font(.system(size: 11, design: .monospaced)).foregroundStyle(.white.opacity(0.62))
        Spacer()
        Button(saved ? "Saved" : "Save") { save() }
          .buttonStyle(OnboardingButtonStyle(prominent: true))
          .disabled(saved)
      }
      if !warning.isEmpty {
        Text(warning)
          .font(.system(size: 12, weight: .medium))
          .foregroundStyle(practiceWarning)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
      if saved {
        Label("Clip saved with the silent edges trimmed", systemImage: "checkmark.circle.fill")
          .font(.system(size: 13, weight: .semibold))
          .foregroundStyle(practiceGreen)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
    .onAppear {
      model.duration = audio.duration
      model.end = audio.duration
      done = saved
    }
    .onDisappear { audio.stop() }
  }

  private var waveformPanel: some View {
    GeometryReader { geo in
      let width = geo.size.width, height = geo.size.height
      let duration = max(0.1, audio.duration)
      let startX = CGFloat(model.start / duration) * width
      let endX = CGFloat(model.end / duration) * width
      ZStack(alignment: .topLeading) {
        RoundedRectangle(cornerRadius: 16, style: .continuous)
          .fill(.white.opacity(0.055))
        Canvas { context, size in
          let bars = audio.waveform
          guard !bars.isEmpty else { return }
          let middle = size.height * 0.5
          let maximum = size.height * 0.6
          let slot = size.width / CGFloat(bars.count)
          for (index, value) in bars.enumerated() {
            let barHeight = max(3, min(1, value) * maximum)
            let x = CGFloat(index) * slot + slot * 0.2
            let rect = CGRect(x: x, y: middle - barHeight / 2, width: max(1.5, slot * 0.6), height: barHeight)
            let inside = rect.midX >= startX && rect.midX <= endX
            context.fill(
              Path(roundedRect: rect, cornerRadius: slot * 0.2),
              with: .color(inside ? Color(red: 0.93, green: 0.75, blue: 0.36) : Color.white.opacity(0.22)))
          }
          // Dim the trimmed-away edges.
          context.fill(Path(CGRect(x: 0, y: 0, width: startX, height: size.height)), with: .color(.black.opacity(0.22)))
          context.fill(Path(CGRect(x: endX, y: 0, width: max(0, size.width - endX), height: size.height)), with: .color(.black.opacity(0.22)))
        }
        if audio.currentTime > 0 || audio.isPlaying {
          let x = CGFloat(min(1, max(0, audio.currentTime / duration))) * width
          Rectangle().fill(.white.opacity(0.85))
            .frame(width: 1.5, height: height * 0.74)
            .position(x: x, y: height / 2)
        }
        trimHandle(x: startX, width: width, height: height, isStart: true)
        trimHandle(x: endX, width: width, height: height, isStart: false)
      }
      .coordinateSpace(name: "trim")
      .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
      .overlay(
        RoundedRectangle(cornerRadius: 16, style: .continuous)
          .strokeBorder(.white.opacity(0.1), lineWidth: 1))
    }
  }

  private func trimHandle(x: CGFloat, width: CGFloat, height: CGFloat, isStart: Bool) -> some View {
    Capsule()
      .fill(Color(red: 0.95, green: 0.78, blue: 0.38))
      .frame(width: 12, height: height * 0.74)
      .overlay(Capsule().fill(.white.opacity(0.9)).frame(width: 2, height: height * 0.2))
      .shadow(color: .black.opacity(0.3), radius: 4, y: 2)
      .position(x: max(6, min(width - 6, x)), y: height / 2)
      .gesture(
        DragGesture(minimumDistance: 0, coordinateSpace: .named("trim"))
          .onChanged { value in
            let time = Double(max(0, min(width, value.location.x)) / width) * audio.duration
            if isStart {
              model.start = max(0, min(time, model.end - 0.3))
            } else {
              model.end = min(audio.duration, max(time, model.start + 0.3))
            }
            saved = false
            warning = ""
            done = false
            audio.pause()
          })
      .accessibilityLabel(isStart ? "Trim start handle" : "Trim end handle")
  }

  private func save() {
    switch model.outcome() {
    case .solved:
      audio.pause()
      saved = true
      warning = ""
      done = true
    case .cutsSpeech:
      saved = false
      done = false
      warning = "That removes part of the recording. Keep all the audio."
    case .notTrimmed:
      saved = false
      done = false
      warning = "Trim the silent edges: drag both handles inward until only the voice remains."
    }
  }
}

// MARK: - 4. Remove duplicates

struct RemoveDuplicatesPracticeView: View {
  @Binding var done: Bool
  @State private var selected: Set<String> = []
  @State private var removed = false
  private let ledger = LedgerPracticeModel.standard

  private var missing: Set<String> { ledger.missing(selected: selected) }
  private var wrong: Set<String> { ledger.wronglySelected(selected: selected) }

  var body: some View {
    VStack(spacing: 10) {
      PracticeBanner(
        instruction: "Remove the duplicate charges",
        caption: "Trip expenses.csv · Keep one copy of each charge")
      VStack(spacing: 0) {
        HStack {
          Text("Trip expenses · Ledger")
            .font(.system(size: 13, weight: .bold, design: .monospaced))
            .foregroundStyle(.black.opacity(0.78))
          Spacer()
          Text("San Francisco, CA")
            .font(.system(size: 11, design: .monospaced))
            .foregroundStyle(.black.opacity(0.5))
        }
        .padding(.horizontal, 16).padding(.vertical, 11)
        Rectangle().fill(Color.black.opacity(0.12)).frame(height: 1)
        ScrollView {
          VStack(spacing: 6) {
            ForEach(ledger.rows) { row in ledgerRow(row) }
          }
          .padding(12)
        }
        .frame(maxHeight: 300)
      }
      .background(
        Color(red: 0.93, green: 0.945, blue: 0.885),
        in: RoundedRectangle(cornerRadius: 18, style: .continuous))
      .overlay(
        RoundedRectangle(cornerRadius: 18, style: .continuous)
          .strokeBorder(Color.black.opacity(0.08), lineWidth: 1))
      .shadow(color: .black.opacity(0.18), radius: 12, y: 4)
      .environment(\.colorScheme, .light)
      HStack(spacing: 12) {
        Text(statusText)
          .font(.system(size: 12))
          .foregroundStyle(.white.opacity(0.68))
        Spacer()
        Button(removed ? "Removed" : "Remove selected charges") { removeSelected() }
          .buttonStyle(OnboardingButtonStyle(prominent: true))
          .disabled(removed || !missing.isEmpty || !wrong.isEmpty)
      }
      if !wrong.isEmpty {
        Text("Keep one copy of each charge. Unique charges shouldn't be removed.")
          .font(.system(size: 12, weight: .medium))
          .foregroundStyle(practiceWarning)
          .frame(maxWidth: .infinity, alignment: .leading)
      } else if let hint = ledger.hint(selected: selected), !removed {
        Text(hint)
          .font(.system(size: 12, weight: .medium))
          .foregroundStyle(practiceGreen)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
      if removed {
        Label("Duplicate charges removed — one copy of each charge kept.", systemImage: "checkmark.circle.fill")
          .font(.system(size: 13, weight: .semibold))
          .foregroundStyle(practiceGreen)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
    .onAppear { done = removed }
  }

  private var statusText: String {
    if removed { return "Ledger balanced" }
    if !wrong.isEmpty { return "A unique charge is selected" }
    if missing.isEmpty { return "All duplicates selected — ready to remove" }
    return "\(missing.count) duplicate charge(s) still to remove"
  }

  private func ledgerRow(_ row: LedgerRow) -> some View {
    let isSelected = selected.contains(row.id)
    return Button {
      guard !removed else { return }
      if isSelected { selected.remove(row.id) } else { selected.insert(row.id) }
      done = false
    } label: {
      HStack(spacing: 10) {
        Image(systemName: isSelected ? "checkmark.square.fill" : "square")
          .font(.system(size: 16))
          .foregroundStyle(isSelected ? Color(red: 0.2, green: 0.6, blue: 0.34) : Color.black.opacity(0.42))
        Text(row.date)
          .font(.system(size: 12, design: .monospaced))
          .foregroundStyle(.black.opacity(0.6))
          .frame(width: 56, alignment: .leading)
        Text(row.merchant)
          .font(.system(size: 13, weight: .medium))
          .foregroundStyle(.black.opacity(0.86))
          .strikethrough(isSelected)
        Spacer(minLength: 4)
        Text(row.amount)
          .font(.system(size: 13, weight: .semibold, design: .monospaced))
          .foregroundStyle(.black.opacity(0.86))
          .strikethrough(isSelected)
      }
      .padding(.horizontal, 10)
      .frame(height: 34)
      .background(
        Color.white.opacity(isSelected ? 0.62 : 0.34),
        in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
    .buttonStyle(.plain)
    .disabled(removed)
  }

  private func removeSelected() {
    guard ledger.isSolved(selected: selected) else { return }
    removed = true
    done = true
  }
}

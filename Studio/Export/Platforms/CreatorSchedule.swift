import SwiftUI

/// Dates shown in the picker use the same local clock as the creator pages.
struct CreatorSchedule {
    let calendar: Calendar
    let earliest: Date
    let latest: Date

    init(douyin: Bool, now: Date = .now, calendar: Calendar = Calendar(identifier: .gregorian)) {
        self.calendar = calendar
        earliest = douyin ? now.addingTimeInterval(CreatorPost.douyinDelay.lowerBound) : Date(timeIntervalSince1970: TimeInterval(CreatorPost.minute(now) + 60))
        latest = douyin ? now.addingTimeInterval(CreatorPost.douyinDelay.upperBound) : .distantFuture
    }

    func selectable(_ interval: DateInterval) -> Bool {
        interval.end > earliest && interval.start <= latest
    }

    func day(_ date: Date, keepingTimeOf time: Date) -> Date? {
        calendar.date(bySettingHour: calendar.component(.hour, from: time),
                      minute: calendar.component(.minute, from: time), second: 0, of: date, matchingPolicy: .strict)
            .flatMap { calendar.isDate($0, inSameDayAs: date) ? $0 : nil }
    }

    static func clock(_ hour: Int, _ minute: Int) -> String {
        String(format: "%02d:%02d", hour, minute)
    }

    static func parse(_ input: String) -> (hour: Int, minute: Int)? {
        let value = input.replacingOccurrences(of: "：", with: ":").trimmingCharacters(in: .whitespaces)
        let parts = value.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, (1...2).contains(parts[0].count), parts[1].count == 2,
              parts.allSatisfy({ $0.allSatisfy(\.isNumber) }),
              let hour = Int(parts[0]), let minute = Int(parts[1]), hour < 24, minute < 60 else { return nil }
        return (hour, minute)
    }

    func time(_ input: String, on day: Date) -> Date? {
        guard let parts = Self.parse(input),
              let date = calendar.date(bySettingHour: parts.hour, minute: parts.minute, second: 0,
                                       of: day, matchingPolicy: .strict),
              calendar.isDate(date, inSameDayAs: day), date >= earliest, date <= latest else { return nil }
        return date
    }
}

struct CreatorSchedulePicker: View {
    let instant: Int64
    let douyin: Bool
    let select: (Int64) -> Void
    private enum Panel: String, Identifiable {
        case calendar, clock
        var id: String { rawValue }
    }
    @State private var panel: Panel?

    var body: some View {
        let schedule = CreatorSchedule(douyin: douyin)
        let cal = schedule.calendar
        let date = Date(timeIntervalSince1970: TimeInterval(instant))
        let weekday = ["周日", "周一", "周二", "周三", "周四", "周五", "周六"][cal.component(.weekday, from: date) - 1]
        let relative = cal.isDateInToday(date) ? "今天" : cal.isDateInTomorrow(date) ? "明天" : weekday
        let sameYear = cal.isDate(date, equalTo: .now, toGranularity: .year)
        let year = sameYear ? "" : "\(cal.component(.year, from: date))年"
        let day = year + "\(cal.component(.month, from: date))月\(cal.component(.day, from: date))日"
        let clock = CreatorSchedule.clock(cal.component(.hour, from: date), cal.component(.minute, from: date))
        HStack(spacing: 8) {
            pickerButton(.calendar, label: "发布日期", value: day, detail: sameYear ? relative : nil)
            pickerButton(.clock, label: "发布时间", value: clock).frame(width: 118)
        }
        .popover(item: $panel, arrowEdge: .trailing) { choice in
            Group {
                switch choice {
                case .calendar: PostCalendar(date: date, schedule: schedule, choose: apply)
                case .clock: PostClock(date: date, schedule: schedule, initial: clock, choose: apply)
                }
            }
            .padding(16).frame(width: 292)
            .background(Color(nsColor: .windowBackgroundColor).opacity(0.94))
        }
    }

    private func apply(_ value: Date) {
        select(CreatorPost.minute(value))
        panel = nil
    }

    private func pickerButton(_ choice: Panel, label: String, value: String, detail: String? = nil) -> some View {
        Button { panel = choice } label: {
            HStack(spacing: 7) {
                Image(systemName: choice.rawValue).font(.system(size: 14, weight: .medium)).foregroundStyle(Color.accentColor)
                Text(value).font(.system(size: 14, weight: .medium)).monospacedDigit()
                if let detail { Text(detail).font(.callout).foregroundStyle(.secondary) }
                Spacer(minLength: 0)
                Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
            }
            .lineLimit(1).padding(.horizontal, 11).frame(height: 35)
            .background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(
                panel == choice ? Color.accentColor : Color.primary.opacity(0.1)))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle(scale: 0.98, hover: .tile(9)))
        .accessibilityLabel(label).accessibilityValue(value + (detail ?? ""))
    }
}

private struct PostCalendar: View {
    let date: Date
    let schedule: CreatorSchedule
    let choose: (Date) -> Void
    @State private var offset = 0
    private var cal: Calendar { schedule.calendar }

    var body: some View {
        let first = cal.dateInterval(of: .month, for: date)!.start
        let month = cal.date(byAdding: .month, value: offset, to: first)!
        let blanks = (cal.component(.weekday, from: month) + 5) % 7
        let count = cal.range(of: .day, in: .month, for: month)!.count
        VStack(spacing: 12) {
            HStack {
                Text(verbatim: "\(cal.component(.year, from: month)) 年 \(cal.component(.month, from: month)) 月")
                    .font(.headline)
                Spacer()
                monthButton(month, by: -1)
                monthButton(month, by: 1)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 3), count: 7), spacing: 4) {
                ForEach(["一", "二", "三", "四", "五", "六", "日"], id: \.self) { name in
                    Text(name).font(.caption).foregroundStyle(.secondary).padding(.bottom, 3)
                }
                ForEach(0..<blanks, id: \.self) { _ in Color.clear.frame(height: 30) }
                ForEach(0..<count, id: \.self) { i in
                    dayButton(cal.date(byAdding: .day, value: i, to: month)!)
                }
            }
            Divider()
            HStack {
                ForEach(0..<3, id: \.self) { i in
                    let day = cal.date(byAdding: .day, value: i, to: Date.now)!
                    Button(["今天", "明天", "后天"][i]) { select(day) }
                        .disabled(!available(day))
                }
                Spacer()
            }
        }
    }

    private func monthButton(_ month: Date, by step: Int) -> some View {
        let next = cal.date(byAdding: .month, value: step, to: month)!
        return Button { offset += step } label: {
            Image(systemName: step < 0 ? "chevron.left" : "chevron.right")
                .frame(width: 24, height: 24).contentShape(Rectangle())
        }
        .accessibilityLabel(step < 0 ? "上一月" : "下一月")
        .buttonStyle(PressStyle()).disabled(!schedule.selectable(cal.dateInterval(of: .month, for: next)!))
    }

    private func available(_ day: Date) -> Bool {
        schedule.selectable(cal.dateInterval(of: .day, for: day)!) && schedule.day(day, keepingTimeOf: date) != nil
    }

    private func select(_ day: Date) {
        if let value = schedule.day(day, keepingTimeOf: date) { choose(value) }
    }

    private func dayButton(_ day: Date) -> some View {
        let selected = cal.isDate(day, inSameDayAs: date)
        let today = cal.isDateInToday(day)
        return Button { select(day) } label: {
            Text(String(cal.component(.day, from: day))).monospacedDigit()
                .fontWeight(selected || today ? .semibold : .regular)
                .foregroundStyle(selected ? Color.white : today ? Color.accentColor : Color.primary)
                .frame(maxWidth: .infinity).frame(height: 30)
                .background(selected ? Color.accentColor : Color.clear, in: RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle(hover: .tile(8))).studioNavigationFocus().disabled(!available(day))
        .accessibilityLabel(day.formatted(date: .complete, time: .omitted))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct PostClock: View {
    let date: Date
    let schedule: CreatorSchedule
    let initial: String
    let choose: (Date) -> Void
    @State private var input: String
    @Environment(\.dismiss) private var dismiss

    init(date: Date, schedule: CreatorSchedule, initial: String, choose: @escaping (Date) -> Void) {
        self.date = date
        self.schedule = schedule
        self.initial = initial
        self.choose = choose
        _input = State(initialValue: initial)
    }

    var body: some View {
        let chosen = schedule.time(input, on: date)
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("选择时间").font(.headline)
                Spacer()
                TextField("HH:mm", text: $input)
                    .font(.system(size: 19, weight: .semibold, design: .rounded)).monospacedDigit()
                    .multilineTextAlignment(.center).textFieldStyle(.plain)
                    .frame(width: 78, height: 32)
                    .background(.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
                    .accessibilityLabel("输入时分").help("输入 24 小时时间，例如 18:35")
                    .onSubmit { if let chosen { choose(chosen) } }
            }
            grid(hours: true)
            grid(hours: false)
            Divider()
            HStack {
                if chosen == nil {
                    Text(CreatorSchedule.parse(input) == nil ? "请输入 HH:mm" : "超出可选时间")
                        .font(.caption).foregroundStyle(.orange)
                }
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("确定") { if let chosen { choose(chosen) } }
                    .keyboardShortcut(.defaultAction).disabled(chosen == nil)
            }
        }
    }

    private func grid(hours: Bool) -> some View {
        let parts = CreatorSchedule.parse(input)
        let current = hours ? parts?.hour : parts?.minute
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(hours ? "小时" : "分钟").fontWeight(.medium)
                Spacer()
                if !hours { Text("可在上方输入精确时间") }
            }.font(.caption).foregroundStyle(.secondary)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 6), spacing: 4) {
                ForEach(0..<(hours ? 24 : 12), id: \.self) { i in
                    let value = hours ? i : i * 5
                    let selected = value == current
                    Button {
                        let t = parts ?? CreatorSchedule.parse(initial)!
                        input = CreatorSchedule.clock(hours ? value : t.hour, hours ? t.minute : value)
                    } label: {
                        Text(String(format: "%02d", value)).monospacedDigit()
                            .foregroundStyle(selected ? Color.white : Color.primary)
                            .frame(maxWidth: .infinity).frame(height: 28)
                            .background(selected ? Color.accentColor : .primary.opacity(0.045),
                                        in: RoundedRectangle(cornerRadius: 7))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PressStyle()).accessibilityLabel("\(value)" + (hours ? "时" : "分"))
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
        }
    }
}

@main enum USBStartPolicyCheck {
    static func main() {
        var policy = USBStartPolicy()
        precondition(!policy.update(connected: true, enabled: false, idle: true))
        policy.reconsider()
        precondition(policy.update(connected: true, enabled: true, idle: true))
        precondition(!policy.update(connected: true, enabled: true, idle: true))
        precondition(!policy.update(connected: false, enabled: true, idle: false))
        precondition(!policy.update(connected: true, enabled: true, idle: false))
        precondition(policy.update(connected: true, enabled: true, idle: true))
        precondition(!policy.update(connected: true, enabled: true, idle: true))
        precondition(!policy.update(connected: false, enabled: true, idle: true))
        precondition(policy.update(connected: true, enabled: true, idle: true))
        print("PASS: opt-in start, manual stop behavior, and reconnect during session cleanup.")
    }
}

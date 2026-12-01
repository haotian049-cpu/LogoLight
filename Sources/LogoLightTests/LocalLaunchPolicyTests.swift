import LogoLightCore

@MainActor
func localLaunchPolicyTests(_ t: TestHarness) {
    t.test("battery launch stays native, AC arms once and unplug restores once") {
        var power = LightingPowerPolicy()
        t.expectEqual(power.observe(nil), .none)
        t.expectEqual(power.observe(false), .none)
        t.expectEqual(power.observe(true), .startAdaptive)
        t.expectEqual(power.observe(true), .none)
        t.expectEqual(power.observe(false), .restore)
        t.expectEqual(power.observe(false), .none)
        t.expectEqual(power.observe(true), .startAdaptive)
        t.expectEqual(power.observe(nil), .restore)
        t.expectEqual(power.observe(true), .none)
    }

    t.test("launch already plugged in stays native until a fresh connection") {
        var power = LightingPowerPolicy()
        t.expectEqual(power.observe(true), .none)
        t.expectEqual(power.observe(true), .none)
        t.expectEqual(power.observe(false), .restore)
        t.expectEqual(power.observe(true), .startAdaptive)
    }

    t.test("every isolation flag prevents hardware and automatic startup") {
        for key in LocalLaunchPolicy.isolationFlags {
            for value in ["", "0", "1"] {
                let policy = LocalLaunchPolicy(environment: [key: value])
                t.expect(!policy.hardware)
                t.expect(!policy.startOnPowerConnection)
            }
        }
    }

    t.test("maintenance launch disables effects from future power connections") {
        let policy = LocalLaunchPolicy(environment: ["LOGOLIGHT_START_DISARMED": "1"])
        t.expect(policy.hardware)
        t.expect(!policy.startOnPowerConnection)
    }

    t.test("ordinary launch allows effects on future power connections") {
        let policy = LocalLaunchPolicy(environment: [:])
        t.expect(policy.hardware)
        t.expect(policy.startOnPowerConnection)
    }
}

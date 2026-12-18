import LocalAuthentication
import Testing
@testable import JHenTaiNativeUI

@Suite("Host lock bugfixes")
struct HostLockBugfixTests {
    @Test("PIN md5 matches Dart keyToMd5 lowercase hex")
    func pinMd5MatchesDart() {
        #expect(AppLockPin.md5Hex("0000") == "4a7d1ed414474e4033ac29ccb8653d9b")
        #expect(AppLockPin.md5Hex("1234") == "81dc9bdb52d04dc20036dbd8313ed055")
        #expect(AppLockPin.unlocks(pin: "0000", encryptedPassword: "4A7D1ED414474E4033AC29CCB8653D9B"))
        #expect(!AppLockPin.unlocks(pin: "0001", encryptedPassword: "4a7d1ed414474e4033ac29ccb8653d9b"))
        #expect(!AppLockPin.unlocks(pin: "00000", encryptedPassword: "4a7d1ed414474e4033ac29ccb8653d9b"))
        #expect(!AppLockPin.unlocks(pin: "0000", encryptedPassword: ""))
        #expect(AppLockPin.unlocks(pin: "abcd", encryptedPassword: AppLockPin.md5Hex("abcd")))
    }

    @Test("Locked sheets stay dismissed and biometrics never fall back to device passcode")
    func sheetGateAndBiometricPolicy() {
        #expect(AppLockPresentation.shouldPresentSheet(isLocked: true, sourcePresented: true) == false)
        #expect(AppLockPresentation.shouldPresentSheet(isLocked: false, sourcePresented: true))
        #expect(AppLockPresentation.shouldPresentSheet(isLocked: false, sourcePresented: false) == false)
        #expect(AppLockPresentation.authenticationPolicy(enableBiometricAuth: true) == .deviceOwnerAuthenticationWithBiometrics)
        #expect(AppLockPresentation.authenticationPolicy(enableBiometricAuth: false) == nil)
        #expect(AppLockPresentation.authenticationPolicy(enableBiometricAuth: true) != .deviceOwnerAuthentication)
        // Biometric-only (no app PIN) keeps a device-auth fallback so an
        // unavailable Face ID can never leave the user with no unlock method.
        #expect(AppLockPresentation.authenticationPolicy(
            enableBiometricAuth: true,
            hasAppPassword: false
        ) == .deviceOwnerAuthentication)
        #expect(AppLockPresentation.authenticationPolicy(
            enableBiometricAuth: true,
            hasAppPassword: true
        ) == .deviceOwnerAuthenticationWithBiometrics)

        // Incomplete lock configurations must not count as an enforceable lock.
        #expect(AppLockPolicy(enablePasswordAuth: true).lockEnabled == false)
        #expect(AppLockPolicy(enableBiometricAuth: true).lockEnabled == false)
        #expect(AppLockPolicy(enableBiometricAuth: true, supportBiometricAuth: true).lockEnabled)
        #expect(AppLockPolicy(
            enablePasswordAuth: true,
            encryptedPassword: AppLockPin.md5Hex("1234")
        ).lockEnabled)
    }
}

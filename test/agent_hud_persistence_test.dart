// Phase D1: Agent HUD defaults on and persists across restarts.
import 'package:even_g2_r1_poc/src/wearable_controller.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    // The controller builds a BLE client; answer its platform channel.
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('flutter_reactive_ble_method'),
          (call) async => null,
        );
  });

  test('Agent HUD starts on by default and honors a stored off', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    expect(
      agentHudEnabledAtStartup(await SharedPreferences.getInstance()),
      isTrue,
    );
    SharedPreferences.setMockInitialValues(<String, Object>{
      agentHudPreferenceKey: false,
    });
    expect(
      agentHudEnabledAtStartup(await SharedPreferences.getInstance()),
      isFalse,
    );
    SharedPreferences.setMockInitialValues(<String, Object>{
      agentHudPreferenceKey: true,
    });
    expect(
      agentHudEnabledAtStartup(await SharedPreferences.getInstance()),
      isTrue,
    );
  });

  test('the preference key is stable', () {
    expect(agentHudPreferenceKey, 'agent_hud_enabled');
  });

  test('turning Agent HUD off is saved; turning it on is saved', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final controller = WearableController();
    addTearDown(controller.dispose);

    controller.setSliceModeEnabled(true);
    await pumpEventQueue();
    expect(controller.sliceModeEnabled, isTrue);
    var preferences = await SharedPreferences.getInstance();
    expect(preferences.getBool(agentHudPreferenceKey), isTrue);

    controller.setSliceModeEnabled(false);
    await pumpEventQueue();
    expect(controller.sliceModeEnabled, isFalse);
    preferences = await SharedPreferences.getInstance();
    expect(preferences.getBool(agentHudPreferenceKey), isFalse);
  });

  test('the startup restore does not rewrite the stored choice', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      agentHudPreferenceKey: false,
    });
    final controller = WearableController();
    addTearDown(controller.dispose);
    // The startup path restores without persisting; a stored "off" stays off.
    controller.setSliceModeEnabled(true, persist: false);
    await pumpEventQueue();
    final preferences = await SharedPreferences.getInstance();
    expect(preferences.getBool(agentHudPreferenceKey), isFalse);
  });
}

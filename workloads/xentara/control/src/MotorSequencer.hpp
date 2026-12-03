#pragma once

#include <xentara/cpp-control.h>

#include <chrono>
#include <cstdint>
#include <string>

// Standby/Moving/Pausing state machine for the demo stand's TSM23 servo, driven over
// Modbus/TCP (see workloads/xentara/model.json). Mirrors the CODESYS SEQ_SUPERVISOR /
// PLC_PRG logic in workloads/Codesys/CODESYS-Workflow.md, simplified to the behavior
// actually requested: green button -> spin 90 deg, pause 2s, repeat; red button -> stop.
class MotorSequencer final : public xentara::Control
{
public:
	auto initialize(xentara::InitContext &context) -> void override;
	auto step(xentara::RunContext &context) -> void override;

private:
	enum class State
	{
		Standby,
		Moving,
		Pausing
	};

	// TSM23 Status Code (register 40002) bits that matter here - see
	// Host-Command-Reference_920-0002W_0.pdf p.242 ("SC - Status Code").
	static constexpr std::uint16_t kStatusMoving = 0x0010;
	static constexpr std::uint16_t kStatusFault = 0x0004;
	static constexpr std::uint16_t kStatusAlarmPresent = 0x0200;

	// SCL opcodes sent via the Command Opcode register (40125) - see
	// Host-Command-Reference_920-0002W_0.pdf p.393 ("SCL Command Encoding Table").
	static constexpr std::uint16_t kOpcodeFeedToLength = 0x66; // FL: relative move of "Distance" steps
	static constexpr std::uint16_t kOpcodeStopKillBuffer = 0xE1; // SK: immediate stop

	// Buttons (Opto22 groov RIO1, Modbus discrete inputs)
	xentara::BooleanInput _greenButton;
	xentara::BooleanInput _redButton;

	// Remote start/stop over MQTT (see model.json's "Local MQTT" client / workloads/xentara/README.md) -
	// a plain software string register, written by the MQTT skill whenever a message arrives on
	// xentara/motor/control. Treated as an additional, OR'd-in source for the same button logic below,
	// not a separate command path - "start"/"stop" behave exactly like a Green/Red button press.
	xentara::StringInput _mqttCommand;

	// Button LEDs and traffic light (groov RIO1/RIO2, Modbus coils)
	xentara::BooleanOutput _greenButtonLed;
	xentara::BooleanOutput _redButtonLed;
	xentara::BooleanOutput _greenLight;
	xentara::BooleanOutput _redLight;
	xentara::BooleanOutput _yellowLight;

	// TSM23 servo drive (Modbus holding/input registers)
	xentara::UInt16Input _statusCode;
	xentara::UInt16Input _alarmCode;
	xentara::UInt16Output _commandOpcode;
	xentara::Int16Output _accel;
	xentara::Int16Output _decel;
	xentara::Int16Output _velocity;
	xentara::Int32Output _distance;

	// Latched diagnostics: the Status/Alarm Code values at the moment a real (debounced) fault
	// actually stopped the sequence, so a later "why did it stop" question has an answer instead
	// of a guess - see model.json's "Last Fault Status"/"Last Fault Alarm" registers.
	xentara::UInt16Output _lastFaultStatus;
	xentara::UInt16Output _lastFaultAlarm;

	// Tunables, overridable from the "parameters" block of the Control element in
	// model.json (same role as the Par_* variables in the CODESYS MOTOR POU).
	std::int16_t _accelValue = 50; // 10 RPM/sec units -> 500 RPM/sec
	std::int16_t _decelValue = 50;
	std::int16_t _velocityValue = 120; // 0.25 RPM units -> 30 RPM
	std::int32_t _distanceSteps = 5000; // 90 deg at 20000 steps/rev (see CODESYS-Workflow.md)
	std::chrono::system_clock::duration _pauseDuration = std::chrono::seconds(2);

	State _state = State::Standby;
	bool _prevGreenButton = false;
	bool _prevRedButton = false;
	// Last-seen MQTT command string, for value-change detection (see _mqttCommand above) - this is
	// change detection, not a true "new message" edge: publishing the same command twice in a row
	// with nothing different in between won't re-trigger, same as holding a physical button down.
	std::string _prevMqttCommand;
	bool _justEnteredMoving = false;
	std::chrono::system_clock::time_point _phaseStart;

	// Debounce for the drive fault/alarm check: requires the condition to persist for this many
	// consecutive 100ms cycles before actually stopping, so a single corrupted Modbus read (this
	// drive's Modbus/TCP stack doesn't cleanly isolate concurrent connections, confirmed by probing
	// it directly - see CLAUDE.md) can't look like a real fault and silently kill the run.
	static constexpr std::uint8_t kFaultDebounceCycles = 3;
	std::uint8_t _consecutiveFaultCycles = 0;

	auto issueMove(xentara::RunContext &context) -> void;
	auto issueStop(xentara::RunContext &context) -> void;
};

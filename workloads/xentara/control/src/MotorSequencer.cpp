#include "MotorSequencer.hpp"

// Registers MotorSequencer with Xentara. Exactly one such object must exist, in a
// source file (never a header) - see xentara::ControlExporter.
const xentara::ControlExporter<MotorSequencer> kMotorSequencerExporter;

auto MotorSequencer::initialize(xentara::InitContext &context) -> void
{
	auto &config = context.config();

	_greenButton = config.getDataPoint("greenButton");
	_redButton = config.getDataPoint("redButton");
	_mqttCommand = config.getDataPoint("mqttCommand");

	_greenButtonLed = config.getDataPoint("greenButtonLed");
	_redButtonLed = config.getDataPoint("redButtonLed");
	_greenLight = config.getDataPoint("greenLight");
	_redLight = config.getDataPoint("redLight");
	_yellowLight = config.getDataPoint("yellowLight");

	_statusCode = config.getDataPoint("statusCode");
	_alarmCode = config.getDataPoint("alarmCode");
	_commandOpcode = config.getDataPoint("commandOpcode");
	_accel = config.getDataPoint("accel");
	_decel = config.getDataPoint("decel");
	_velocity = config.getDataPoint("velocity");
	_distance = config.getDataPoint("distance");
	_lastFaultStatus = config.getDataPoint("lastFaultStatus");
	_lastFaultAlarm = config.getDataPoint("lastFaultAlarm");

	_accelValue = config.getInt16("accelValue", _accelValue);
	_decelValue = config.getInt16("decelValue", _decelValue);
	_velocityValue = config.getInt16("velocityValue", _velocityValue);
	_distanceSteps = config.getInt32("distanceSteps", _distanceSteps);
	const auto pauseSeconds = config.getDouble("pauseSeconds", 2.0);
	_pauseDuration = std::chrono::duration_cast<std::chrono::system_clock::duration>(
		std::chrono::duration<double>(pauseSeconds));
}

auto MotorSequencer::issueMove(xentara::RunContext &context) -> void
{
	_accel.write(context, _accelValue);
	_decel.write(context, _decelValue);
	_velocity.write(context, _velocityValue);
	_distance.write(context, _distanceSteps);
	_commandOpcode.write(context, kOpcodeFeedToLength);
}

auto MotorSequencer::issueStop(xentara::RunContext &context) -> void
{
	_commandOpcode.write(context, kOpcodeStopKillBuffer);
}

auto MotorSequencer::step(xentara::RunContext &context) -> void
{
	const auto green = _greenButton.read(context);
	const auto red = _redButton.read(context);
	const auto greenEdge = green && !_prevGreenButton;
	const auto redEdge = red && !_prevRedButton;
	_prevGreenButton = green;
	_prevRedButton = red;

	// MQTT start/stop (xentara/motor/control, see model.json) - a changed command value is treated
	// the same as a button edge, OR'd into the same triggers below. See MotorSequencer.hpp for why
	// this is change detection rather than a true "new message" edge.
	const auto mqttCommand = _mqttCommand.read(context);
	const auto mqttCommandChanged = mqttCommand != _prevMqttCommand;
	const auto mqttStartEdge = mqttCommandChanged && mqttCommand == "start";
	const auto mqttStopEdge = mqttCommandChanged && mqttCommand == "stop";
	_prevMqttCommand = mqttCommand;

	const auto status = _statusCode.read(context);
	const auto alarm = _alarmCode.read(context);
	const auto faultThisCycle = (status & kStatusFault) != 0 || (status & kStatusAlarmPresent) != 0 || alarm != 0;

	// Debounced: only treated as a real fault once it's held for kFaultDebounceCycles in a row,
	// so a single corrupted read can't trigger a stop (see MotorSequencer.hpp).
	_consecutiveFaultCycles = faultThisCycle ? _consecutiveFaultCycles + 1 : 0;
	const auto fault = _consecutiveFaultCycles >= kFaultDebounceCycles;

	const auto now = context.scheduledTimestamp();

	switch (_state)
	{
	case State::Standby:
		if (greenEdge || mqttStartEdge)
		{
			issueMove(context);
			_state = State::Moving;
			_justEnteredMoving = true;
			_phaseStart = now;
		}
		break;

	case State::Moving:
		// Skip the completion check for one cycle right after issuing the move: the
		// write only reaches the drive at the end of this pipeline run, so the status
		// we just read here is still stale (pre-move). Without this, a move that
		// hasn't started yet reads as "not moving" and gets mistaken for "already done".
		if (_justEnteredMoving)
		{
			_justEnteredMoving = false;
		}
		else if ((status & kStatusMoving) == 0)
		{
			_state = State::Pausing;
			_phaseStart = now;
		}
		break;

	case State::Pausing:
		if (now - _phaseStart >= _pauseDuration)
		{
			issueMove(context);
			_state = State::Moving;
			_justEnteredMoving = true;
			_phaseStart = now;
		}
		break;
	}

	// Red button, MQTT 'stop', or a drive fault/alarm always wins, regardless of state - an
	// immediate safety stop, same spirit as the unconditional 'stop' MQTT command in
	// the CODESYS version.
	if (redEdge || mqttStopEdge || fault)
	{
		if (fault)
		{
			// Latched, not overwritten on the next clean read - stays visible until the next
			// fault-triggered stop, so it can be checked well after the fact via the Inspector.
			_lastFaultStatus.write(context, status);
			_lastFaultAlarm.write(context, alarm);
		}
		issueStop(context);
		_state = State::Standby;
	}

	// Lights aligned with button state: green while running, red while stopped.
	const auto running = _state != State::Standby;
	_greenButtonLed.write(context, running);
	_greenLight.write(context, running);
	_redButtonLed.write(context, !running);
	_redLight.write(context, !running);
	_yellowLight.write(context, false);
}

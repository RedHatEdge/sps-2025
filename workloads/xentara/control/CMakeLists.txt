cmake_minimum_required(VERSION 3.25)

project(motor-sequencer-control LANGUAGES CXX)

find_package(XentaraCPPControl REQUIRED)

add_library(
	motor-sequencer-control MODULE
	"src/MotorSequencer.cpp"
)

target_compile_features(motor-sequencer-control PRIVATE cxx_std_20)

target_link_libraries(
	motor-sequencer-control
	PRIVATE
	Xentara::cpp-control
)

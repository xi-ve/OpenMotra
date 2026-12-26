"""OpenMotra 3D Biomechanical Humanized Dual Apple Watch IMU Simulator."""

from .catalog_compiler import load_full_catalog_specs
from .continuous_timeline import ContinuousTimelineResult, simulate_continuous_gym_session
from .exercises import EXERCISE_SPECS
from .kinematics import HumanizationConfig, SimulationResult, simulate_exercise
from .pose_to_watch_imu import PoseWatchIMUResult, pose_sequence_to_dual_watch_imu, pose_sequence_to_watch_imu
from .rig import ExerciseSpec

__all__ = [
    "HumanizationConfig",
    "SimulationResult",
    "simulate_exercise",
    "EXERCISE_SPECS",
    "ExerciseSpec",
    "load_full_catalog_specs",
    "PoseWatchIMUResult",
    "pose_sequence_to_watch_imu",
    "pose_sequence_to_dual_watch_imu",
    "ContinuousTimelineResult",
    "simulate_continuous_gym_session",
]

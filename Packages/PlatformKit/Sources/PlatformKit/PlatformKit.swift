import os

/// Subsystem shared by every module's logger; `Diagnostics` collects exactly this one.
let logSubsystem = "com.raykibul.chalkcast"

/// Module-wide logger.
let log = Logger(subsystem: logSubsystem, category: "PlatformKit")

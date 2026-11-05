class_name AppBuild
extends RefCounted
## Packaging policy. Desktop tools retain explicit diagnostic switches.

static func diagnostics_allowed() -> bool:
	return not OS.has_feature("android") or bool(ProjectSettings.get_setting("application/config/diagnostics", false))


static func android_files_dir() -> String:
	var package_name := str(ProjectSettings.get_setting("application/config/android_package", "com.miragevr.tt"))
	return "/sdcard/Android/data/%s/files" % package_name

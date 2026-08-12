use std::{
    env, fs,
    path::{Path, PathBuf},
    process::Command,
};

#[cfg(feature = "gui")]
use gtk::{
    Application, ApplicationWindow, Box as GtkBox, Button, HeaderBar, Label, Orientation,
    ScrolledWindow, TextBuffer, TextView, WrapMode, glib, prelude::*,
};

#[cfg(feature = "gui")]
const APP_ID: &str = "io.github.ctmarius.RealToneSetup";
const REALTONE_USB_ID: &str = "12ba:00ff";

#[cfg(feature = "gui")]
fn main() -> glib::ExitCode {
    let app = Application::builder().application_id(APP_ID).build();
    app.connect_activate(build_ui);
    app.run()
}

#[cfg(not(feature = "gui"))]
fn main() {
    println!("{}", collect_diagnosis().render());
    eprintln!("Run with `cargo run --features gui` for the GTK interface.");
}

#[cfg(feature = "gui")]
fn build_ui(app: &Application) {
    let report = TextBuffer::new(None);
    report.set_text(&collect_diagnosis().render());

    let status = Label::new(Some("Read-only diagnostic and capture validation"));
    status.add_css_class("title-3");
    status.set_xalign(0.0);

    let refresh = Button::with_label("Refresh diagnostic");
    let report_for_refresh = report.clone();
    refresh.connect_clicked(move |_| {
        report_for_refresh.set_text(&collect_diagnosis().render());
    });

    let capture_test = Button::with_label("Test cable capture");
    let report_for_capture = report.clone();
    capture_test.connect_clicked(move |_| {
        report_for_capture.set_text(&format!(
            "{}\n\nCapture test\n{}",
            collect_diagnosis().render(),
            test_realtone_capture()
        ));
    });

    let setup_preview = Button::with_label("Preview Raw ALSA setup");
    let report_for_preview = report.clone();
    setup_preview.connect_clicked(move |_| {
        report_for_preview.set_text(&format!(
            "{}\n\nRaw ALSA setup preview\n{}",
            collect_diagnosis().render(),
            raw_alsa_setup_preview()
        ));
    });

    let header = HeaderBar::new();
    header.set_title_widget(Some(&Label::new(Some("RealTone Setup"))));
    header.pack_end(&refresh);
    header.pack_end(&capture_test);
    header.pack_end(&setup_preview);

    let text_view = TextView::with_buffer(&report);
    text_view.set_editable(false);
    text_view.set_cursor_visible(false);
    text_view.set_monospace(true);
    text_view.set_wrap_mode(WrapMode::WordChar);
    text_view.set_margin_top(18);
    text_view.set_margin_bottom(18);
    text_view.set_margin_start(18);
    text_view.set_margin_end(18);

    let content = GtkBox::new(Orientation::Vertical, 12);
    content.set_margin_top(18);
    content.set_margin_bottom(18);
    content.set_margin_start(18);
    content.set_margin_end(18);
    content.append(&status);

    let scroller = ScrolledWindow::builder()
        .child(&text_view)
        .vexpand(true)
        .min_content_height(460)
        .build();
    content.append(&scroller);

    let window = ApplicationWindow::builder()
        .application(app)
        .title("RealTone Setup")
        .default_width(760)
        .default_height(600)
        .child(&content)
        .build();
    window.set_titlebar(Some(&header));
    window.present();
}

#[derive(Debug)]
struct Diagnosis {
    audio_server: String,
    realtone: String,
    alsa: String,
    bottles: String,
    configuration: String,
    next_step: String,
}

impl Diagnosis {
    fn render(&self) -> String {
        format!(
            "Audio server\n{}\n\nRealTone cable\n{}\n\nALSA capture devices\n{}\n\nBottles\n{}\n\nExisting configuration\n{}\n\nRecommended next step\n{}\n",
            self.audio_server,
            self.realtone,
            self.alsa,
            self.bottles,
            self.configuration,
            self.next_step,
        )
    }
}

fn collect_diagnosis() -> Diagnosis {
    let pactl_info = command_output("pactl", ["info"]);
    let audio_server = classify_audio_server(&pactl_info);
    let lsusb = command_output("lsusb", []);
    let cable_line = find_realtone_usb(&lsusb);
    let alsa_card = find_realtone_alsa_card();
    let arecord = command_output("arecord", ["-l"]);
    let bottle_paths = discover_bottles();
    let bottles = summarize_bottles(&bottle_paths);
    let existing_asoundrc = home_dir().join(".asoundrc");

    let realtone = match (cable_line, alsa_card.as_deref()) {
        (Some(line), Some(card_id)) => format!(
            "Detected USB device {}.\n{}\nMapped through sysfs to stable ALSA device hw:CARD={card_id},DEV=0.",
            REALTONE_USB_ID, line
        ),
        (Some(line), None) => format!(
            "Detected USB device {}.\n{}\nThe cable has not exposed a matching ALSA card yet. Reconnect it and refresh before setup.",
            REALTONE_USB_ID, line
        ),
        (None, Some(card_id)) => format!(
            "Mapped a RealTone ALSA card to hw:CARD={card_id},DEV=0, but lsusb did not report {}. Setup remains disabled until both checks agree.",
            REALTONE_USB_ID
        ),
        (None, None) => format!(
            "Not detected. Connect a RealTone cable (USB ID {}) and refresh.\nNo generic USB audio device is treated as a RealTone cable.",
            REALTONE_USB_ID
        ),
    };

    let configuration = if existing_asoundrc.exists() {
        format!(
            "{} exists. This app will not overwrite it; a later setup step will present a reversible, device-specific change.",
            existing_asoundrc.display()
        )
    } else {
        "No user ALSA override was found.".to_owned()
    };

    let next_step = if cable_line.is_none() || alsa_card.is_none() {
        "Connect the RealTone cable. Setup actions remain disabled until its VID:PID and ALSA capture profile are verified.".to_owned()
    } else if bottle_paths.is_empty() {
        "The cable is available. Install or create a Bottles gaming bottle; this app can attach a profile later.".to_owned()
    } else {
        "The cable and at least one bottle are available. Run “Test cable capture” before any configuration is applied.".to_owned()
    };

    Diagnosis {
        audio_server,
        realtone,
        alsa: summarize_command(&arecord, "No ALSA capture devices were reported."),
        bottles,
        configuration,
        next_step,
    }
}

fn command_output<const N: usize>(program: &str, args: [&str; N]) -> String {
    Command::new(program)
        .args(args)
        .output()
        .map(|output| String::from_utf8_lossy(&output.stdout).trim().to_owned())
        .unwrap_or_else(|error| format!("{program} unavailable: {error}"))
}

fn classify_audio_server(pactl_info: &str) -> String {
    if pactl_info.to_ascii_lowercase().contains("pipewire") {
        "PipeWire with PulseAudio compatibility is active. PulseAudio configuration files will not be modified.".to_owned()
    } else if pactl_info.contains("Server Name:") {
        "PulseAudio is active. Any future setup will use an isolated, reversible configuration path.".to_owned()
    } else {
        format!("Could not determine the active audio server:\n{pactl_info}")
    }
}

fn find_realtone_usb(lsusb: &str) -> Option<&str> {
    lsusb
        .lines()
        .find(|line| line.to_ascii_lowercase().contains(REALTONE_USB_ID))
}

fn find_realtone_alsa_card() -> Option<String> {
    find_realtone_alsa_card_in(Path::new("/sys/class/sound"))
}

fn test_realtone_capture() -> String {
    let Some(card_id) = find_realtone_alsa_card() else {
        return "Cannot test capture: no RealTone ALSA device is mapped. Connect the cable and refresh."
            .to_owned();
    };
    let device = capture_device_name(&card_id);
    let output = Command::new("arecord")
        .args([
            "-D",
            &device,
            "-f",
            "S16_LE",
            "-r",
            "48000",
            "-c",
            "1",
            "-d",
            "1",
            "-t",
            "raw",
            "/dev/null",
        ])
        .output();

    match output {
        Ok(output) if output.status.success() => format!(
            "Success: captured one second from {device} at 48 kHz, 16-bit mono. No audio file or configuration was created."
        ),
        Ok(output) => {
            let error = String::from_utf8_lossy(&output.stderr).trim().to_owned();
            format!(
                "Capture failed for {device}. The device may be held by PipeWire or another application.\n{}",
                if error.is_empty() {
                    "arecord returned a non-zero status without diagnostic output."
                } else {
                    &error
                }
            )
        }
        Err(error) => format!("Could not start arecord for {device}: {error}"),
    }
}

fn capture_device_name(card_id: &str) -> String {
    format!("hw:CARD={card_id},DEV=0")
}

#[derive(Debug, Clone, PartialEq, Eq)]
struct RocksmithTarget {
    bottle_name: String,
    runner: String,
    executable: String,
}

fn raw_alsa_setup_preview() -> String {
    let Some(card_id) = find_realtone_alsa_card() else {
        return "Cannot create a setup plan: the RealTone cable is not mapped to ALSA.".to_owned();
    };

    let targets = find_rocksmith_targets();
    match targets.as_slice() {
        [] => "Cannot create a setup plan: no Rocksmith2014.exe was found in a Bottles prefix."
            .to_owned(),
        [target] => render_raw_alsa_plan(&card_id, target),
        _ => format!(
            "Cannot select a bottle automatically because multiple Rocksmith installs were found:\n{}\n\nA future selection step will require you to choose one.",
            targets
                .iter()
                .map(|target| format!("- {} ({})", target.bottle_name, target.executable))
                .collect::<Vec<_>>()
                .join("\n")
        ),
    }
}

fn find_rocksmith_targets() -> Vec<RocksmithTarget> {
    discover_bottles()
        .into_iter()
        .filter_map(|bottle| {
            let path = PathBuf::from(bottle);
            let executable = find_rocksmith_executable(&path)?;
            let bottle_name = path.file_name()?.to_str()?.to_owned();
            let runner = read_runner(&path).unwrap_or_else(|| "unknown runner".to_owned());
            Some(RocksmithTarget {
                bottle_name,
                runner,
                executable,
            })
        })
        .collect()
}

fn render_raw_alsa_plan(card_id: &str, target: &RocksmithTarget) -> String {
    let device = capture_device_name(card_id);
    format!(
        "Target bottle: {bottle} ({runner})\nGame: {game}\nInput device: {device}\n\nPlanned bottle-scoped changes:\n1. Use Bottles CLI to set HKCU\\Software\\Wine\\Drivers\\Audio = alsa.\n2. Set HKCU\\Software\\Wine\\Drivers\\winealsa.drv\\ALSAInputDevices to {device} as REG_MULTI_SZ.\n3. Set HKCU\\Software\\Wine\\Drivers\\winealsa.drv\\ALSAOutputDevices to default as REG_MULTI_SZ.\n4. Show a separate Rocksmith.ini diff before editing game settings.\n\nNot changed by this plan: PipeWire/WirePlumber, ~/.asoundrc, udev rules, PulseAudio configuration, installed packages, or the selected bottle until you explicitly apply a reviewed change.",
        bottle = target.bottle_name,
        runner = target.runner,
        game = target.executable,
    )
}

fn find_realtone_alsa_card_in(sound_class: &Path) -> Option<String> {
    let cards = fs::read_dir(sound_class).ok()?;
    for card in cards.flatten() {
        let card_path = card.path();
        let is_card = card_path
            .file_name()
            .and_then(|name| name.to_str())
            .is_some_and(|name| name.starts_with("card"));
        if !is_card || !has_realtone_usb_parent(&card_path) {
            continue;
        }

        if let Some(card_id) = read_trimmed(card_path.join("id")) {
            return Some(card_id);
        }
    }
    None
}

fn has_realtone_usb_parent(card_path: &Path) -> bool {
    let Some(device) = card_path.join("device").canonicalize().ok() else {
        return false;
    };

    device.ancestors().any(|ancestor| {
        let vendor = read_trimmed(ancestor.join("idVendor"));
        let product = read_trimmed(ancestor.join("idProduct"));
        matches!(
            (vendor.as_deref(), product.as_deref()),
            (Some(vendor), Some(product))
                if vendor.eq_ignore_ascii_case("12ba") && product.eq_ignore_ascii_case("00ff")
        )
    })
}

fn read_trimmed(path: PathBuf) -> Option<String> {
    fs::read_to_string(path)
        .ok()
        .map(|contents| contents.trim().to_owned())
        .filter(|contents| !contents.is_empty())
}

fn summarize_command(output: &str, empty_message: &str) -> String {
    if output.is_empty() {
        empty_message.to_owned()
    } else {
        output.to_owned()
    }
}

fn discover_bottles() -> Vec<String> {
    let home = home_dir();
    let roots = [
        home.join(".var/app/com.usebottles.bottles/data/bottles/bottles"),
        home.join(".local/share/bottles/bottles"),
    ];

    roots
        .iter()
        .filter_map(|root| fs::read_dir(root).ok())
        .flat_map(|entries| entries.flatten())
        .filter(|entry| entry.file_type().is_ok_and(|kind| kind.is_dir()))
        .map(|entry| entry.path().display().to_string())
        .collect()
}

fn summarize_bottles(bottles: &[String]) -> String {
    if bottles.is_empty() {
        return "No Bottles prefixes were found in the supported native or Flatpak locations."
            .to_owned();
    }

    let mut report = String::from("Found:\n");
    for bottle in bottles {
        let path = PathBuf::from(bottle);
        let name = path
            .file_name()
            .and_then(|name| name.to_str())
            .unwrap_or(bottle);
        let runner = read_runner(&path).unwrap_or_else(|| "unknown runner".to_owned());
        let game = find_rocksmith_executable(&path);
        let game_status = game.as_deref().map_or_else(
            || "Rocksmith not found".to_owned(),
            |path| format!("Rocksmith: {path}"),
        );
        report.push_str(&format!("- {name} ({runner}; {game_status})\n"));
    }

    let flatpak_root = home_dir().join(".var/app/com.usebottles.bottles");
    if flatpak_root.is_dir() {
        let permissions = command_output(
            "flatpak",
            ["info", "--show-permissions", "com.usebottles.bottles"],
        );
        let device_access = if permissions.contains("devices=all") {
            "enabled"
        } else {
            "not enabled"
        };
        report.push_str(&format!("Flatpak device access: {device_access}."));
    }

    report
}

fn read_runner(bottle: &PathBuf) -> Option<String> {
    fs::read_to_string(bottle.join("bottle.yml"))
        .ok()
        .and_then(|contents| {
            contents
                .lines()
                .find_map(|line| line.strip_prefix("Runner: ").map(str::trim))
                .filter(|runner| !runner.is_empty())
                .map(ToOwned::to_owned)
        })
}

fn find_rocksmith_executable(bottle: &PathBuf) -> Option<String> {
    find_file_named(bottle, "rocksmith2014.exe", 7).map(|path| path.display().to_string())
}

fn find_file_named(root: &PathBuf, target: &str, remaining_depth: u8) -> Option<PathBuf> {
    if remaining_depth == 0 {
        return None;
    }

    let entries = fs::read_dir(root).ok()?;
    for entry in entries.flatten() {
        let path = entry.path();
        if path
            .file_name()
            .and_then(|name| name.to_str())
            .is_some_and(|name| name.eq_ignore_ascii_case(target))
        {
            return Some(path);
        }
        if entry.file_type().is_ok_and(|kind| kind.is_dir()) {
            if let Some(found) = find_file_named(&path, target, remaining_depth - 1) {
                return Some(found);
            }
        }
    }
    None
}

fn home_dir() -> PathBuf {
    env::var_os("HOME")
        .map(PathBuf::from)
        .unwrap_or_else(|| PathBuf::from("."))
}

#[cfg(test)]
mod tests {
    use super::{
        RocksmithTarget, capture_device_name, classify_audio_server, find_realtone_alsa_card_in,
        find_realtone_usb, read_runner, render_raw_alsa_plan,
    };
    use std::{fs, path::PathBuf};

    #[test]
    fn detects_realtone_by_its_usb_identifier() {
        let devices = "Bus 001 Device 004: ID 12BA:00FF Hercules Rocksmith USB Guitar Adapter";
        assert!(find_realtone_usb(devices).is_some());
    }

    #[test]
    fn rejects_unrelated_usb_audio_devices() {
        let devices = "Bus 001 Device 048: ID 046d:0825 Logitech Webcam";
        assert!(find_realtone_usb(devices).is_none());
    }

    #[test]
    fn detects_pipewire_from_pactl() {
        let report = "Server Name: PulseAudio (on PipeWire 1.0.5)";
        assert!(classify_audio_server(report).contains("PipeWire"));
    }

    #[test]
    fn uses_a_stable_alsa_card_address() {
        assert_eq!(
            capture_device_name("Adapter"),
            "hw:CARD=Adapter,DEV=0".to_owned()
        );
    }

    #[test]
    fn raw_alsa_plan_is_bottle_scoped() {
        let target = RocksmithTarget {
            bottle_name: "Rocksmith".to_owned(),
            runner: "sys-wine-11.0".to_owned(),
            executable: "/bottles/Rocksmith/Rocksmith2014.exe".to_owned(),
        };

        let plan = render_raw_alsa_plan("Adapter", &target);

        assert!(plan.contains("hw:CARD=Adapter,DEV=0"));
        assert!(plan.contains("Target bottle: Rocksmith"));
        assert!(plan.contains("Not changed by this plan: PipeWire/WirePlumber"));
    }

    #[test]
    fn reads_runner_from_bottle_metadata() {
        let directory =
            std::env::temp_dir().join(format!("realtone-setup-test-{}", std::process::id()));
        fs::create_dir_all(&directory).unwrap();
        fs::write(
            directory.join("bottle.yml"),
            "Name: Rocksmith\nRunner: soda-9.0-1\n",
        )
        .unwrap();

        assert_eq!(
            read_runner(&PathBuf::from(&directory)),
            Some("soda-9.0-1".to_owned())
        );

        fs::remove_dir_all(directory).unwrap();
    }

    #[cfg(unix)]
    #[test]
    fn maps_realtone_usb_to_its_stable_alsa_card_id() {
        use std::os::unix::fs::symlink;

        let root = std::env::temp_dir().join(format!("realtone-sysfs-test-{}", std::process::id()));
        let card = root.join("class/sound/card7");
        let usb_device = root.join("devices/1-2");
        fs::create_dir_all(usb_device.join("sound/card7")).unwrap();
        fs::create_dir_all(&card).unwrap();
        fs::write(card.join("id"), "Rocksmith\n").unwrap();
        fs::write(usb_device.join("idVendor"), "12BA\n").unwrap();
        fs::write(usb_device.join("idProduct"), "00FF\n").unwrap();
        symlink(usb_device.join("sound/card7"), card.join("device")).unwrap();

        assert_eq!(
            find_realtone_alsa_card_in(&root.join("class/sound")),
            Some("Rocksmith".to_owned())
        );

        fs::remove_dir_all(root).unwrap();
    }
}

use std::{env, fs, path::PathBuf, process::Command};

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

    let status = Label::new(Some("Read-only system diagnostic"));
    status.add_css_class("title-3");
    status.set_xalign(0.0);

    let refresh = Button::with_label("Refresh diagnostic");
    let report_for_refresh = report.clone();
    refresh.connect_clicked(move |_| {
        report_for_refresh.set_text(&collect_diagnosis().render());
    });

    let header = HeaderBar::new();
    header.set_title_widget(Some(&Label::new(Some("RealTone Setup"))));
    header.pack_end(&refresh);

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
    let arecord = command_output("arecord", ["-l"]);
    let bottle_paths = discover_bottles();
    let bottles = summarize_bottles(&bottle_paths);
    let existing_asoundrc = home_dir().join(".asoundrc");

    let realtone = match cable_line {
        Some(line) => format!(
            "Detected USB device {}.\n{}\nThe next version will validate its stable ALSA card ID and capture format.",
            REALTONE_USB_ID, line
        ),
        None => format!(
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

    let next_step = if cable_line.is_none() {
        "Connect the RealTone cable. Setup actions remain disabled until its VID:PID and ALSA capture profile are verified.".to_owned()
    } else if bottle_paths.is_empty() {
        "The cable is available. Install or create a Bottles gaming bottle; this app can attach a profile later.".to_owned()
    } else {
        "The cable and at least one bottle are available. The next milestone will add a test-capture step before any configuration is applied.".to_owned()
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
    use super::{classify_audio_server, find_realtone_usb, read_runner};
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
}

//! `mywc sign`: builds get signed with a certificate that the user already has. mywc never
//! signs before the user has turned this on, because a signature carries the user's name.

use std::ffi::OsString;
use std::fs;
use std::path::{Path, PathBuf};

use crate::args::Result;
use crate::certificates::{self, Certificate, Validity};
use crate::{cache, win};

/// The file with the thumbprint of the chosen certificate.
fn setting() -> Result<PathBuf> {
    cache::root().map(|root| root.with_file_name("signing-certificate"))
}

/// The thumbprint of the certificate that signs all builds, if the user has chosen one.
pub fn chosen() -> Option<String> {
    let text = fs::read_to_string(setting().ok()?).ok()?;
    let text = text.trim();
    (!text.is_empty()).then(|| text.to_string())
}

/// The chosen certificate, or why it can't sign now.
pub fn find(thumbprint: &str) -> Result<Certificate> {
    let found = certificates::list()?.into_iter().find(|c| c.thumbprint == thumbprint);
    let certificate = found.ok_or(
        "your certificate isn't on this PC now. If it is on a USB token, plug it in. To choose \
         another one: mywc sign",
    )?;
    usable(&certificate)?;
    Ok(certificate)
}

fn usable(certificate: &Certificate) -> Result<()> {
    match certificate.validity {
        Validity::Valid => Ok(()),
        Validity::Expired => Err(format!(
            "the certificate of {} was valid only until {}",
            certificate.owner, certificate.last_day
        )),
        Validity::NotYet => {
            Err(format!("the certificate of {} isn't valid yet", certificate.owner))
        }
    }
}

/// Signs a program or DLL. Leaves every other kind of file alone.
pub fn sign(file: &Path, thumbprint: &str, timestamp: Option<&str>) -> Result<()> {
    if !certificates::can_sign(file) {
        return Ok(());
    }
    certificates::sign(&find(thumbprint)?, file, timestamp)
}

fn describe(certificate: &Certificate) -> String {
    let Certificate { thumbprint, owner, issuer, last_day, .. } = certificate;
    let issuer = match certificate.self_signed {
        true => "self-signed".into(),
        false => format!("issued by {issuer}"),
    };
    let valid = match certificate.validity {
        Validity::Valid => format!("valid until {last_day}"),
        Validity::Expired => format!("expired on {last_day}"),
        Validity::NotYet => "not valid yet".into(),
    };
    format!("\n  {thumbprint}\n      {owner}, {issuer}, {valid}")
}

pub fn command(args: &[OsString]) -> Result<i32> {
    let words: Vec<_> = args.iter().map(|a| a.to_string_lossy()).collect();
    match words.split_first().map(|(first, rest)| (&**first, rest)) {
        None => show(),
        Some(("on", rest)) => turn_on(&rest.concat()),
        Some(("off", [])) => turn_off(),
        _ => Err("sign takes only \"on\" or \"off\". Without them, it shows your certificates. \
                  Programs get signed when mywc builds them"
            .into()),
    }
}

fn show() -> Result<i32> {
    let chosen = chosen();
    let list = certificates::list()?;
    match &chosen {
        Some(thumbprint) => {
            println!("mywc signs what it builds with this certificate: {thumbprint}")
        }
        None => println!("mywc doesn't sign what it builds."),
    }
    if list.is_empty() {
        println!(
            "\nThere is no certificate for signing programs on this PC, and mywc doesn't need one.\n\
             If you have one on a USB token, plug it in. If you have one in a file, import it into\n\
             Windows first."
        );
    } else {
        println!("\nCertificates for signing programs on this PC:");
        println!("{}", list.iter().map(describe).collect::<String>().trim_start_matches('\n'));
        println!("\nTo sign everything that mywc builds: mywc sign on");
    }
    if chosen.is_some() {
        println!("To stop signing: mywc sign off");
    }
    Ok(0)
}

/// `wanted`: the start of a thumbprint, or nothing if there is only one certificate.
fn turn_on(wanted: &str) -> Result<i32> {
    let wanted = wanted.replace(' ', "").to_ascii_uppercase();
    let mut fitting = certificates::list()?;
    fitting.retain(|c| c.thumbprint.starts_with(&wanted));
    if wanted.is_empty() && fitting.len() > 1 {
        fitting.retain(|c| c.validity == Validity::Valid);
    }
    let certificate = match &fitting[..] {
        [] if wanted.is_empty() => {
            return Err(
                "there is no valid certificate for signing programs on this PC. mywc works \
                        without one. If you have one on a USB token, plug it in; if you have one \
                        in a file, import it into Windows first"
                    .into(),
            )
        }
        [] => return Err(format!("no certificate starts with {wanted}. To see them: mywc sign")),
        [one] => one,
        several => {
            return Err(format!(
                "there are several certificates. Choose one with the start of its number, for \
                 example: mywc sign on {}\n{}",
                &several[0].thumbprint[..8],
                several.iter().map(describe).collect::<String>()
            ))
        }
    };
    usable(certificate)?;
    let setting = setting()?;
    if let Some(folder) = setting.parent() {
        let _ = fs::create_dir_all(folder);
    }
    fs::write(&setting, &certificate.thumbprint)
        .map_err(|e| format!("can't write {}: {e}", setting.display()))?;
    println!(
        "From now on, mywc signs every program and DLL that it builds with the certificate of\n\
         {} (until {}). \"mywc run\" signs only while Smart App Control is on.\n\n\
         Not for one build: --mywc-no-sign\n\
         For a program that you share: --mywc-timestamp=URL, with the address of a server for time\n\
         stamps from your certificate's issuer. The signature then stays valid after your certificate ends.\n\
         To stop signing: mywc sign off",
        certificate.owner, certificate.last_day
    );
    if certificate.self_signed {
        println!(
            "\nThis certificate is self-signed, so other PCs don't trust it, and Smart App Control\n\
             doesn't either."
        );
    }
    Ok(0)
}

fn turn_off() -> Result<i32> {
    let setting = setting()?;
    if setting.exists() {
        fs::remove_file(&setting)
            .map_err(|e| format!("can't delete {}: {e}", setting.display()))?;
    }
    println!("mywc doesn't sign what it builds any more. Your certificate stays where it is.");
    Ok(0)
}

/// The certificate for `run`, which signs only when that makes a difference on this PC.
/// Signing services can charge for each signature.
pub fn chosen_for_run(wanted: bool) -> Option<String> {
    (wanted && win::smart_app_control() == win::SmartAppControl::On).then(chosen).flatten()
}

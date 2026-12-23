//! forkpoint-net, a virtax guest service: a machine copied from a point keeps the IPv4 address it
//! was captured with, and so does every peer it talks to.
//!
//! A copy of a stack comes up on a network of its own, so every one of its machines gets a new
//! address. The connections that were open at the instant of capture are then between addresses
//! that no longer exist. They stay ESTABLISHED and carry nothing, and Linux retries them for about
//! fifteen minutes before it gives up.
//!
//! This service remembers the machine's address in its own memory, which the point captures with
//! the rest of the machine. When virtax tells it that the machine started from a point, it waits
//! for the new address and then:
//!   - puts the old address back, on `lo`, so the old sockets are local again;
//!   - translates the whole old range to the new one, 1:1 and both ways, with nftables prefix NAT.
//! Inside the machine everything still lives on the old range; on the wire it is the new one. Then
//! it lifts the hold forkpoint put on eth0 just before the capture: until then the copy drops
//! every packet rather than answer a peer's with a reset for a connection it cannot yet see. It
//! needs to be told one thing: how big the stack's network is, as its config, `{"prefix":24}` (24
//! when it is not told). virtax gives a machine its address as a /32, so the machine cannot see it.
//! Every machine of the stack does the same with its own two addresses.
//!
//! virtax's init starts it with the socket to serve on as the last argument.

use std::net::Ipv4Addr;
use std::sync::Arc;
use std::time::{Duration, Instant};

use tokio::io::AsyncWriteExt;
use tokio::net::UnixListener;
use tokio::process::Command;
use tokio::sync::Mutex;
use tokio_stream::wrappers::UnixListenerStream;
use tonic::{Request, Response, Status};

mod proto {
    tonic::include_proto!("virtax.init");
}
use proto::guest_server::{Guest, GuestServer};
use proto::{ConfigureAnswer, ConfigureRequest, HookAnswer, HookRequest, Moment};

/// Where the service says what it did, for whoever waits on a copy.
const STATE: &str = "/run/forkpoint-net";
/// How long a copy may take to get its new address.
const NEW_ADDRESS_WITHIN: Duration = Duration::from_secs(30);

/// The range of `prefix` bits that holds `ip`.
fn range(ip: Ipv4Addr, prefix: u8) -> String {
    let mask = if prefix == 0 { 0 } else { u32::MAX << (32 - prefix) };
    format!("{}/{prefix}", Ipv4Addr::from(u32::from(ip) & mask))
}

/// The size of the stack's network, from the service's config: `{"prefix":24}`.
fn prefix_of(config: &str) -> Option<u8> {
    let after = &config[config.find("\"prefix\"")? + 8..];
    let digits: String = after.trim_start_matches([' ', ':']).chars().take_while(char::is_ascii_digit).collect();
    digits.parse().ok().filter(|p| (8..=30).contains(p))
}

struct Kept {
    /// The address the machine was captured with: the first one the service saw.
    home: Option<Ipv4Addr>,
    /// The size of the stack's network.
    prefix: u8,
    /// The address the translation was last made for.
    mapped_for: Option<Ipv4Addr>,
}

#[derive(Clone)]
struct Service(Arc<Mutex<Kept>>);

/// The machine's own IPv4 address on its first interface with one, as `ip` shows it.
async fn address() -> Option<Ipv4Addr> {
    let out = Command::new("ip").args(["-o", "-4", "addr", "show", "scope", "global"]).output().await.ok()?;
    let text = String::from_utf8_lossy(&out.stdout);
    for line in text.lines() {
        let mut words = line.split_whitespace();
        let device = words.nth(1)?;
        if device == "lo" {
            continue;
        }
        if let Some(cidr) = words.skip_while(|w| *w != "inet").nth(1) {
            return cidr.split_once('/')?.0.parse().ok();
        }
    }
    None
}

async fn run(program: &str, args: &[&str], input: Option<&str>) -> Result<(), String> {
    let mut command = Command::new(program);
    command.args(args).stdin(std::process::Stdio::piped()).stdout(std::process::Stdio::piped()).stderr(std::process::Stdio::piped());
    let mut child = command.spawn().map_err(|e| format!("{program}: {e}"))?;
    if let Some(mut stdin) = child.stdin.take() {
        stdin.write_all(input.unwrap_or("").as_bytes()).await.map_err(|e| format!("{program}: {e}"))?;
    }
    let out = child.wait_with_output().await.map_err(|e| format!("{program}: {e}"))?;
    if out.status.success() {
        Ok(())
    } else {
        Err(format!("{program} {}: {}", args.join(" "), String::from_utf8_lossy(&out.stderr).trim()))
    }
}

/// The machine was captured as `home` and now has `now`: keep `home`'s view of the world.
async fn translate(home: Ipv4Addr, now: Ipv4Addr, prefix: u8) -> Result<(), String> {
    let (old, new) = (range(home, prefix), range(now, prefix));
    // Local again, so the sockets bound to it stay valid. It is there already after a second copy.
    let _ = run("ip", &["addr", "add", &format!("{home}/32"), "dev", "lo"], None).await;
    let rules = format!(
        "table ip forkpoint\ndelete table ip forkpoint\ntable ip forkpoint {{\n\
         chain out  {{ type nat hook output      priority -100; ip daddr {old} dnat ip prefix to {new}; }}\n\
         chain post {{ type nat hook postrouting priority  100; ip saddr {old} snat ip prefix to {new}; }}\n\
         chain pre  {{ type nat hook prerouting  priority -100; ip daddr {new} dnat ip prefix to {old}; }}\n\
         chain in   {{ type nat hook input       priority  100; ip saddr {new} snat ip prefix to {old}; }}\n}}\n"
    );
    run("nft", &["-f", "-"], Some(&rules)).await?;
    release().await;
    Ok(())
}

/// The machine was held before the capture (forkpoint-net hold): it may talk now. Also when there
/// is nothing to translate, or translating failed: a machine held for ever is worse than either.
async fn release() {
    let _ = run("nft", &["delete", "table", "ip", "forkpoint_hold"], None).await;
}

/// A line to init's log. A log that cannot be written must not end the service (panic = abort).
fn say(line: std::fmt::Arguments) {
    use std::io::Write;
    let _ = writeln!(std::io::stdout(), "forkpoint-net: {line}");
}

impl Service {
    /// Remembers the first address the machine has: in the machine that is captured, its own.
    async fn remember(&self) {
        let mut kept = self.0.lock().await;
        if kept.home.is_none() {
            kept.home = address().await;
            if let Some(home) = kept.home {
                say(format_args!("this machine is {home}"));
            }
        }
    }

    /// After a start from a point: wait for the new address and translate to it.
    async fn follow(self) {
        let started = Instant::now();
        let (Some(home), prefix) = ({ let k = self.0.lock().await; (k.home, k.prefix) }) else {
            say(format_args!("started from a point, but it never saw its old address"));
            release().await;
            return;
        };
        while started.elapsed() < NEW_ADDRESS_WITHIN {
            match address().await {
                Some(now) if now == home => {}
                Some(now) => {
                    let mut kept = self.0.lock().await;
                    if kept.mapped_for == Some(now) {
                        return;
                    }
                    match translate(home, now, prefix).await {
                        Ok(()) => {
                            kept.mapped_for = Some(now);
                            let took = started.elapsed().as_millis();
                            let (old, new) = (range(home, prefix), range(now, prefix));
                            say(format_args!("{old} is kept on {new}, in {took} ms"));
                            let said = format!("{{\"home\":\"{home}\",\"now\":\"{now}\",\"old\":\"{old}\",\"new\":\"{new}\",\"ms\":{took}}}\n");
                            let _ = std::fs::write(STATE, said);
                        }
                        // Still held: better no traffic than traffic on the wrong addresses. No
                        // /run/forkpoint-net either, so forkpoint fails the copy.
                        Err(why) => say(format_args!("could not translate {home} to {now}: {why}")),
                    }
                    return;
                }
                None => {}
            }
            tokio::time::sleep(Duration::from_millis(20)).await;
        }
        say(format_args!("the address is still {home} after {NEW_ADDRESS_WITHIN:?}: same network, nothing to do"));
        release().await;
    }
}

#[tonic::async_trait]
impl Guest for Service {
    async fn configure(&self, request: Request<ConfigureRequest>) -> Result<Response<ConfigureAnswer>, Status> {
        let request = request.into_inner();
        let prefix = prefix_of(&request.config).unwrap_or(24);
        say(format_args!("serving machine {}, its network a /{prefix}", request.machine));
        self.0.lock().await.prefix = prefix;
        self.remember().await;
        Ok(Response::new(ConfigureAnswer { configured: true }))
    }

    async fn hook(&self, request: Request<HookRequest>) -> Result<Response<HookAnswer>, Status> {
        match request.into_inner().moment() {
            Moment::HookBeforeCapture => self.remember().await,
            // The answer has to come back within init's few seconds; the new address may come later.
            Moment::HookAfterStartFromPoint => {
                tokio::spawn(self.clone().follow());
            }
            Moment::HookAfterWake => {}
        }
        Ok(Response::new(HookAnswer { done: true }))
    }
}

#[tokio::main(flavor = "current_thread")]
async fn main() -> Result<(), Box<dyn std::error::Error>> {
    let socket = std::env::args().next_back().ok_or("init names the socket as the last argument")?;
    let service = Service(Arc::new(Mutex::new(Kept { home: None, prefix: 24, mapped_for: None })));
    service.remember().await;
    let listener = UnixListener::bind(&socket)?;
    tonic::transport::Server::builder()
        .add_service(GuestServer::new(service))
        .serve_with_incoming(UnixListenerStream::new(listener))
        .await?;
    Ok(())
}

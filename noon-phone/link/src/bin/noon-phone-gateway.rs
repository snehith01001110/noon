//! `noon-phone-gateway`: the Mac's side of Noon for iPhone (src/gateway.rs).

fn main() {
    let token = std::env::var(noon_link::gateway::RELAY_TOKEN_ENV).ok();
    let options = match noon_link::gateway::Options::parse(std::env::args().skip(1))
        .and_then(|options| options.with_relay_token(token))
    {
        Ok(options) => options,
        Err(e) => {
            eprintln!("noon-phone-gateway: {e:#}");
            std::process::exit(2);
        }
    };
    let runtime = tokio::runtime::Builder::new_multi_thread()
        .worker_threads(2)
        .thread_name("noon-phone-gateway")
        .enable_all()
        .build()
        .expect("the gateway's runtime starts");
    if let Err(e) = runtime.block_on(noon_link::gateway::run(options)) {
        eprintln!("noon-phone-gateway: {e:#}");
        std::process::exit(1);
    }
}

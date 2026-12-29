fn main() -> Result<(), Box<dyn std::error::Error>> {
    let args: Vec<_> = std::env::args().skip(1).collect();
    #[cfg(unix)]
    if args.first().is_some_and(|arg| arg == "init-pilot") {
        return spider_chain::bft_runtime::pilot::init(&args[1..]);
    }
    if args.len() != 1 {
        return Err("usage: spider-validator <private-config.json> | init-pilot /absolute/new-dir [RPC_PORT TX_PORT [INTERVAL_MS]]".into());
    }
    spider_chain::bft_runtime::run(&args[0])
}

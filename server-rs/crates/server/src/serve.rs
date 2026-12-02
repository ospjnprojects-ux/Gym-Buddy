//! The HTTP/1.1 server: our own accept loop (hyper) so we control header limits, slow-client timeouts, the
//! number of open connections (backpressure) and graceful shutdown (SPEC 24: answer first, stop within ~8 s).
use crate::{build_app, open_state, Args};
use axum::extract::ConnectInfo;
use gb_core::config::Config;
use gb_core::state::AppState;
use hyper::body::Incoming;
use hyper_util::rt::{TokioIo, TokioTimer};
use hyper_util::service::TowerToHyperService;
use std::net::SocketAddr;
use std::process::ExitCode;
use std::sync::Arc;
use std::time::Duration;
use tokio::net::TcpListener;
use tokio::sync::Semaphore;

pub fn run(args: Args) -> ExitCode {
    let cfg = Config::from_env(args.port, args.data.clone());
    let rt = match tokio::runtime::Builder::new_multi_thread()
        .worker_threads(cfg.workers)
        .max_blocking_threads(cfg.blocking_threads)
        .thread_keep_alive(Duration::from_secs(20))
        .thread_stack_size(1024 * 1024)
        .enable_all()
        .build()
    {
        Ok(rt) => rt,
        Err(e) => {
            eprintln!("gymbuddy-server: cannot start the runtime: {e}");
            return ExitCode::from(1);
        }
    };
    rt.block_on(async move {
        let st = match open_state(cfg) {
            Ok(s) => s,
            Err(e) => {
                eprintln!("gymbuddy-server: {e}");
                return ExitCode::from(2);
            }
        };
        match serve(st).await {
            Ok(()) => ExitCode::SUCCESS,
            Err(e) => {
                eprintln!("gymbuddy-server: {e}");
                ExitCode::from(1)
            }
        }
    })
}

async fn shutdown_signal(st: AppState) {
    let mut rx = st.shutdown_rx();
    let ctrl_c = async {
        let _ = tokio::signal::ctrl_c().await;
    };
    #[cfg(unix)]
    let term = async {
        match tokio::signal::unix::signal(tokio::signal::unix::SignalKind::terminate()) {
            Ok(mut s) => {
                s.recv().await;
            }
            Err(_) => std::future::pending::<()>().await,
        }
    };
    #[cfg(not(unix))]
    let term = std::future::pending::<()>();
    let admin = async move {
        while !*rx.borrow() {
            if rx.changed().await.is_err() {
                break;
            }
        }
    };
    tokio::select! {
        _ = ctrl_c => {},
        _ = term => {},
        _ = admin => {},
    }
}

async fn serve(st: AppState) -> Result<(), String> {
    let addr: SocketAddr = format!("{}:{}", st.cfg.bind, st.cfg.port)
        .parse()
        .map_err(|e| format!("bad bind address: {e}"))?;
    let listener = TcpListener::bind(addr)
        .await
        .map_err(|e| format!("cannot listen on {addr}: {e}"))?;
    st.logbook.emit(
        "INFO",
        "system",
        &format!(
            "GymBuddy server (Rust {}) listening on port {}",
            crate::VERSION,
            st.cfg.port
        ),
    );
    eprintln!(
        "gymbuddy-server {} listening on http://{}",
        crate::VERSION,
        addr
    );

    gb_files::start_background(&st);
    gb_labels::start(&st);
    gb_admin::start_background(&st);

    let app = build_app(st.clone());
    let conns = Arc::new(Semaphore::new(st.cfg.max_connections));
    let graceful = hyper_util::server::graceful::GracefulShutdown::new();
    let stop = shutdown_signal(st.clone());
    tokio::pin!(stop);

    loop {
        // backpressure: never more than max_connections open sockets (the OS queues the rest in its backlog)
        let permit = tokio::select! {
            p = conns.clone().acquire_owned() => match p { Ok(p) => p, Err(_) => break },
            _ = &mut stop => break,
        };
        let (sock, peer) = tokio::select! {
            r = listener.accept() => match r {
                Ok(x) => x,
                Err(_) => { tokio::time::sleep(Duration::from_millis(50)).await; continue; }
            },
            _ = &mut stop => break,
        };
        let _ = sock.set_nodelay(true);
        let svc =
            tower::ServiceExt::map_request(app.clone(), move |mut r: http::Request<Incoming>| {
                r.extensions_mut().insert(ConnectInfo(peer));
                r
            });
        let hyper_svc = TowerToHyperService::new(svc);
        let mut builder = hyper::server::conn::http1::Builder::new();
        builder
            .timer(TokioTimer::new())
            .header_read_timeout(Duration::from_secs(30))
            .keep_alive(true)
            .max_buf_size(256 * 1024)
            .max_headers(256);
        let conn = builder.serve_connection(
            TokioIo::new(crate::lenient::LenientIo::new(sock)),
            hyper_svc,
        );
        let fut = graceful.watch(conn);
        tokio::spawn(async move {
            let _ = fut.await;
            drop(permit);
        });
    }
    drop(listener);
    st.logbook.emit("INFO", "system", "shutting down");
    // answers in flight finish; the label worker and the tunnel are stopped; hard exit after 8 s
    let st2 = st.clone();
    let cleanup = async move {
        gb_labels::stop(&st2).await;
        gb_admin::on_shutdown(&st2).await;
        graceful.shutdown().await;
    };
    if tokio::time::timeout(Duration::from_secs(8), cleanup)
        .await
        .is_err()
    {
        eprintln!("gymbuddy-server: shutdown took longer than 8 s; exiting anyway");
    }
    st.db.close_idle();
    st.logbook.flush();
    Ok(())
}

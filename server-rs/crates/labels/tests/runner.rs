//! Runner + worker protocol tests. The real label engine NEVER runs here: the worker script is replaced by tiny fake
//! scripts run with the server's own venv Python (skipped when that venv is absent).
#![allow(clippy::result_large_err)]
use gb_core::config::Config;
use gb_core::db::Db;
use gb_core::logbook::Logbook;
use gb_core::state::AppState;
use gb_labels::service::{self, Svc};
use serde_json::{json, Value};
use std::path::{Path, PathBuf};
use std::sync::Arc;

const BC: &str = "4006381333931";

fn repo() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("..")
        .join("..")
        .join("..")
}

fn venv_python() -> Option<PathBuf> {
    let p = if cfg!(windows) {
        repo()
            .join("server")
            .join(".venv")
            .join("Scripts")
            .join("python.exe")
    } else {
        repo()
            .join("server")
            .join(".venv")
            .join("bin")
            .join("python")
    };
    p.is_file().then_some(p)
}

struct Env {
    dir: PathBuf,
    st: AppState,
    svc: Arc<Svc>,
}

impl Drop for Env {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.dir);
    }
}

fn setup(name: &str, labels: Value, script: Option<&str>) -> Env {
    let dir = std::env::temp_dir().join(format!(
        "gb-labels-test-{name}-{}",
        gb_core::util::token_hex(4)
    ));
    let data = dir.join("data");
    std::fs::create_dir_all(data.join("products").join(BC)).unwrap();
    std::fs::write(
        data.join("products").join(BC).join("nutrition.jpg"),
        b"\xff\xd8\xff fake",
    )
    .unwrap();
    std::fs::write(
        data.join("products").join(BC).join("product.png"),
        b"\x89PNG fake",
    )
    .unwrap();
    std::fs::write(
        data.join("settings.json"),
        serde_json::to_vec(&json!({"labels": labels})).unwrap(),
    )
    .unwrap();
    let cfg = Config::from_env(Some(1), Some(data.clone()));
    let db = Db::open(&data.join("gymbuddy.db"), 1, false).unwrap();
    let st = AppState::new(cfg, db, Logbook::new(&data));
    let mut svc = Svc::new(&st);
    if let Some(src) = script {
        let p = dir.join("fake_worker.py");
        std::fs::write(&p, src).unwrap();
        svc.worker_script = Some(p);
    }
    Env {
        dir,
        st,
        svc: Arc::new(svc),
    }
}

fn base_labels(python: &Path) -> Value {
    json!({"python": python.to_string_lossy(), "min_free_mb_read": 0, "min_free_mb_cutout": 0, "start_delay_s": 0,
           "threads": 3, "timeout_s": 10})
}

fn queue(e: &Env) -> Value {
    serde_json::from_slice(&std::fs::read(e.st.cfg.data.join("labels_queue.json")).unwrap())
        .unwrap()
}

fn label(e: &Env) -> Value {
    serde_json::from_slice(
        &std::fs::read(e.st.cfg.data.join("products").join(BC).join("label.json")).unwrap(),
    )
    .unwrap()
}

async fn enqueue(e: &Env, kind: &str) {
    let (svc, st, kind) = (e.svc.clone(), e.st.clone(), kind.to_string());
    let r = tokio::task::spawn_blocking(move || svc.enqueue(&st, &kind, Some(BC), false, "admin"))
        .await
        .unwrap();
    assert_eq!(r.ok().unwrap()["queued"], json!([BC]));
}

const OCR_OK: &str = r#"
import json, os, sys
job = json.load(open(sys.argv[1], encoding="utf-8"))
items = [{"box": [[10, 10], [200, 10], [200, 40], [10, 40]], "text": "Energy 250 kcal", "score": 0.9},
         {"box": [[10, 60], [200, 60], [200, 90], [10, 90]], "text": "Protein 5 g", "score": 0.9},
         {"box": [[10, 110], [300, 110], [300, 140], [10, 140]], "text": "4006381333931", "score": 0.9}]
probe = {"omp": os.environ.get("OMP_NUM_THREADS"), "pyvars": [k for k in os.environ if k.upper().startswith("PYTHON")],
         "cwd": os.getcwd(), "job": job, "stdin": sys.stdin is None or sys.stdin.read() == ""}
open(os.path.join(job["out_dir"], "..", "probe.json"), "w").write(json.dumps(probe))
res = {"ok": True, "engine": {"name": "fake", "version": "1", "model": "m", "runtime": "r", "preprocessing": "raw"},
       "load_s": 0.1, "photos": {r: {"items": items, "seconds": 0.2, "size": [100, 100]} for r in job["photos"]},
       "peak_mb": 10}
open(job["result_path"], "w", encoding="utf-8").write(json.dumps(res))
"#;

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn engine_missing_fails_fast_with_plain_reason() {
    let e = setup(
        "missing",
        json!({"python": "C:/nowhere/python.exe", "min_free_mb_read": 0}),
        None,
    );
    enqueue(&e, "read").await;
    assert!(e.svc.clone().run_once(e.st.clone()).await);
    let q = queue(&e);
    assert_eq!(q["jobs"], json!([]));
    let h = &q["history"][0];
    assert_eq!(h["state"], "failed");
    assert_eq!(h["reason"], service::ENGINE_MISSING);
    assert_eq!(h["attempts"], 1);
    let lab = label(&e);
    assert_eq!(lab["state"], "failed");
    assert_eq!(lab["version"], 1);
    assert!(lab["failed_at"].as_str().unwrap().ends_with('Z'));
    // nothing more to do
    assert!(!e.svc.clone().run_once(e.st.clone()).await);
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn ram_gate_backs_off_and_busy_phones_wait() {
    let e = setup(
        "ram",
        json!({"min_free_mb_read": 64000, "backoff_first_s": 30, "busy_wait_s": 7}),
        None,
    );
    if gb_core::sysinfo::free_ram_mb().is_none() {
        return;
    }
    enqueue(&e, "read").await;
    assert!(!e.svc.clone().run_once(e.st.clone()).await);
    let j = &queue(&e)["jobs"][0];
    assert_eq!(j["state"], "queued");
    assert_eq!(j["ram_waits"], 1);
    let note = j["note"].as_str().unwrap();
    assert!(
        note.starts_with("waiting for free memory: ")
            && note.ends_with("needs 64000 MB (next try in 30 s)"),
        "{note}"
    );
    assert!(j["not_before"].as_f64().unwrap() > service::now_f() + 25.0);
    // a second job of the other kind still runs first when it fits ("a smaller job may go first")
    let st = e.st.clone();
    let view = tokio::task::spawn_blocking({
        let svc = e.svc.clone();
        move || svc.status(&st, true)
    })
    .await
    .unwrap();
    assert!(view["queue"][0]["waiting_until"]
        .as_str()
        .unwrap()
        .ends_with('Z'));
    assert_eq!(view["settings"]["min_free_mb_read"], 64000);

    // busy phones: every ready job waits busy_wait_s
    let e2 = setup("busy", json!({"min_free_mb_read": 0}), None);
    enqueue(&e2, "read").await;
    e2.st.clients.track(gb_core::tracking::Seen {
        path: "/api/sync",
        ip: "192.0.2.1",
        user_agent: "GymBuddy/1.0",
        device: "",
        build_header: "",
        username: None,
    });
    assert!(!e2.svc.clone().run_once(e2.st.clone()).await);
    let j = &queue(&e2)["jobs"][0];
    assert_eq!(j["note"], "waiting: phones are syncing with the server");
    assert_eq!(j["state"], "queued");
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn recover_requeues_running_jobs() {
    let e = setup("recover", json!({}), None);
    let q = json!({"version": 1, "jobs": [{"id": "aaaaaaaaaaaa", "barcode": BC, "kind": "read", "state": "running",
        "source": "admin", "created_at": "2026-01-01T00:00:00Z", "started_at": "2026-01-01T00:00:01Z",
        "finished_at": null, "attempts": 1, "ram_waits": 0, "not_before": 0, "note": null, "reason": null,
        "extra_key": "kept"}], "history": []});
    std::fs::write(
        e.st.cfg.data.join("labels_queue.json"),
        serde_json::to_vec(&q).unwrap(),
    )
    .unwrap();
    assert_eq!(e.svc.recover(&e.st), 1);
    let j = &queue(&e)["jobs"][0];
    assert_eq!(j["state"], "queued");
    assert_eq!(j["note"], "resumed after a server restart");
    assert_eq!(j["started_at"], Value::Null);
    assert_eq!(j["extra_key"], "kept");
    // already queued is not added twice
    let (svc, st) = (e.svc.clone(), e.st.clone());
    let r = tokio::task::spawn_blocking(move || {
        svc.enqueue(&st, "read", Some(BC), false, "admin").unwrap()
    })
    .await
    .unwrap();
    assert_eq!(r["already_queued"], json!([BC]));
    assert_eq!(r["queued"], json!([]));
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn worker_protocol_read_ok() {
    let Some(py) = venv_python() else { return };
    std::env::set_var("PYTHONGBTEST", "1");
    let e = setup("readok", base_labels(&py), Some(OCR_OK));
    enqueue(&e, "read").await;
    assert!(e.svc.clone().run_once(e.st.clone()).await);
    let q = queue(&e);
    assert_eq!(q["history"][0]["state"], "done", "{q}");
    assert!(q["history"][0]["note"].as_str().unwrap().ends_with(" s"));
    let lab = label(&e);
    assert_eq!(lab["state"], "ready");
    assert_eq!(lab["result"], "primary");
    assert_eq!(lab["parser"], "f1.2-1");
    assert_eq!(lab["engine"]["name"], "fake");
    assert_eq!(lab["merged"]["nutrition"]["energy_kcal"], 250.0);
    assert_eq!(lab["merged"]["nutrition"]["protein_g"], 5.0);
    assert_eq!(lab["barcode_check"]["matches_label"], true);
    assert_eq!(lab["timings"]["model_load_s"], 0.1);
    assert_eq!(lab["photos"]["nutrition"]["seconds"], 0.2);
    let probe: Value = serde_json::from_slice(
        &std::fs::read(e.st.cfg.data.join("labels_work").join("probe.json")).unwrap(),
    )
    .unwrap();
    assert_eq!(probe["omp"], "3");
    assert_eq!(probe["pyvars"], json!([]));
    assert_eq!(probe["job"]["kind"], "ocr");
    assert_eq!(probe["job"]["threads"], 3);
    assert!(probe["job"]["photos"]["nutrition"]
        .as_str()
        .unwrap()
        .ends_with("nutrition.jpg"));
    assert!(probe["cwd"]
        .as_str()
        .unwrap()
        .ends_with(q["history"][0]["id"].as_str().unwrap()));
    // the work folder of a finished job is removed
    assert!(!e
        .st
        .cfg
        .data
        .join("labels_work")
        .join(q["history"][0]["id"].as_str().unwrap())
        .exists());
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn worker_protocol_failures() {
    let Some(py) = venv_python() else { return };
    // handled failure: the worker's plain reason
    let e = setup("fail", base_labels(&py), Some(
        "import json,sys\njob=json.load(open(sys.argv[1]))\nopen(job['result_path'],'w').write(json.dumps({'ok':False,'reason':'no text found'}))\nsys.exit(2)\n",
    ));
    enqueue(&e, "read").await;
    assert!(e.svc.clone().run_once(e.st.clone()).await);
    assert_eq!(queue(&e)["history"][0]["reason"], "no text found");
    assert_eq!(label(&e)["state"], "failed");
    // crash without a result: exit code reason, stderr tail kept in last_failure.txt
    let e = setup(
        "crash",
        base_labels(&py),
        Some("import sys\nsys.stderr.write('boom trace')\nsys.exit(3)\n"),
    );
    enqueue(&e, "read").await;
    assert!(e.svc.clone().run_once(e.st.clone()).await);
    assert_eq!(
        queue(&e)["history"][0]["reason"],
        "the label engine stopped without a result (exit code 3)"
    );
    let lf = std::fs::read_to_string(e.st.cfg.data.join("labels_work").join("last_failure.txt"))
        .unwrap();
    assert_eq!(lf, "boom trace");
    // a cut-out that does not produce valid WebP files
    let e = setup("badcut", base_labels(&py), Some(
        "import json,sys,os\njob=json.load(open(sys.argv[1]))\nopen(os.path.join(job['out_dir'],'cutout.webp'),'wb').write(b'nope')\nopen(job['result_path'],'w').write(json.dumps({'ok':True}))\n",
    ));
    enqueue(&e, "cutout").await;
    assert!(e.svc.clone().run_once(e.st.clone()).await);
    assert_eq!(
        queue(&e)["history"][0]["reason"],
        "the label engine did not produce a valid cutout.webp"
    );
    let lab = label(&e);
    assert_eq!(lab["cutout"]["state"], "failed");
    assert_eq!(lab["state"], "none");
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn worker_protocol_cutout_ok_and_timeout() {
    let Some(py) = venv_python() else { return };
    let e = setup("cut", base_labels(&py), Some(
        "import json,sys,os\njob=json.load(open(sys.argv[1]))\nw=b'RIFF\\x24\\x00\\x00\\x00WEBPVP8 '+b'\\x00'*24\nfor n in ('cutout.webp','clean.webp'):\n    open(os.path.join(job['out_dir'],n),'wb').write(w)\nopen(job['result_path'],'w').write(json.dumps({'ok':True,'engine':{'name':'fake','composite':'x'},'load_s':0.5,'seconds':1.25,'files':['cutout.webp','clean.webp'],'peak_mb':5}))\n",
    ));
    enqueue(&e, "cutout").await;
    assert!(e.svc.clone().run_once(e.st.clone()).await);
    let lab = label(&e);
    assert_eq!(lab["cutout"]["state"], "ready", "{lab}");
    assert_eq!(lab["cutout"]["timings"]["mask_s"], 1.25);
    assert_eq!(lab["cutout"]["files"], json!(["cutout.webp", "clean.webp"]));
    assert!(e.svc.image(BC, "cutout").is_some() && e.svc.image(BC, "clean").is_some());
    let r = e.svc.result(BC).unwrap();
    assert_eq!(r["has_cutout"], true);
    assert_eq!(
        r["photos"],
        json!({"nutrition": true, "ingredients": false, "product": true})
    );

    // timeout: killed by handle after timeout_s (minimum 10 s)
    let e = setup(
        "timeout",
        base_labels(&py),
        Some("import time\ntime.sleep(60)\n"),
    );
    enqueue(&e, "read").await;
    let t0 = std::time::Instant::now();
    assert!(e.svc.clone().run_once(e.st.clone()).await);
    assert!(t0.elapsed().as_secs() < 30);
    assert_eq!(
        queue(&e)["history"][0]["reason"],
        "the job took longer than 10 s and was stopped"
    );
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn stop_interrupts_and_requeues() {
    let Some(py) = venv_python() else { return };
    let e = setup(
        "stop",
        base_labels(&py),
        Some("import time\ntime.sleep(60)\n"),
    );
    enqueue(&e, "read").await;
    e.svc.start(&e.st);
    // wait until the job runs
    for _ in 0..100 {
        if queue(&e)["jobs"][0]["state"] == "running" {
            break;
        }
        tokio::time::sleep(std::time::Duration::from_millis(100)).await;
    }
    assert_eq!(queue(&e)["jobs"][0]["state"], "running");
    assert!(e.svc.is_running());
    let t0 = std::time::Instant::now();
    e.svc.stop().await;
    assert!(t0.elapsed().as_secs() < 8);
    let j = &queue(&e)["jobs"][0];
    assert_eq!(j["state"], "queued");
    assert_eq!(j["note"], "interrupted by a server stop; will run again");
    assert!(!e.svc.is_running());
}

#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]
#![cfg_attr(not(feature = "desktop"), allow(dead_code))]
mod acp;
mod cli;
#[cfg(feature = "desktop")]
mod desktop;
mod environment;
mod files;
mod protocol;
mod runner;
mod storage;

#[cfg(feature = "desktop")]
fn main() {
    desktop::run()
}

#[cfg(not(feature = "desktop"))]
fn main() {}

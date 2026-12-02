use std::time::Duration;

pub fn watch_parent() {
    #[cfg(unix)]
    {
        unsafe extern "C" {
            fn getppid() -> i32;
        }
        let parent = unsafe { getppid() };
        std::thread::spawn(move || loop {
            std::thread::sleep(Duration::from_millis(500));
            if unsafe { getppid() } != parent {
                std::process::exit(1);
            }
        });
    }
}

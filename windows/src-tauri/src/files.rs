use std::path::{Path, PathBuf};

pub fn project_file(folder: &Path, path: &Path) -> Result<PathBuf, String> {
    if !folder.is_absolute() || !folder.is_dir() {
        return Err("Choose a project folder first.".into());
    }
    let dir = folder.canonicalize().map_err(|e| e.to_string())?;
    // Reject references to remote machines and device namespaces before touching the target.
    let name = path.to_string_lossy();
    if name.starts_with(['/', '\\']) && cfg!(windows)
        || name.starts_with("//")
        || name.contains('\0')
    {
        return Err("Only local files in this project can be revealed.".into());
    }
    let candidate = if path.is_absolute() {
        path.to_owned()
    } else {
        dir.join(path)
    };
    let target = candidate
        .canonicalize()
        .map_err(|_| "Couldn’t find this file in the project.")?;
    if !target.starts_with(&dir) || !target.is_file() {
        return Err("Only files inside this project can be revealed.".into());
    }
    Ok(target)
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn verify_files_before_opening_explorer() {
        let tmp = tempfile::tempdir().unwrap();
        let folder = tmp.path().join("folder");
        std::fs::create_dir(&folder).unwrap();
        std::fs::write(folder.join("example 1.txt"), "ok").unwrap();
        std::fs::write(tmp.path().join("other.txt"), "outside").unwrap();
        assert!(project_file(&folder, Path::new("example 1.txt")).is_ok());
        assert!(project_file(&folder, Path::new("../other.txt")).is_err());
        assert!(project_file(&folder, Path::new("//foreign/share/file")).is_err());
        assert!(project_file(&folder, Path::new(".")).is_err());
        #[cfg(unix)]
        {
            std::os::unix::fs::symlink(tmp.path().join("other.txt"), folder.join("linked"))
                .unwrap();
            assert!(project_file(&folder, Path::new("linked")).is_err());
        }
    }
}

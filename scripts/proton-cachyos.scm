#!/usr/bin/env -S guile -e main -s
!#
;;; Install the latest proton-cachyos x86-64-v3 build for Steam.
;;; Usage: proton-cachyos.scm [compatibilitytools.d dir]

(use-modules (ice-9 match)
             (ice-9 popen)
             (ice-9 rdelim)
             (json)
             (srfi srfi-1))

(define (jref obj key)
  (match (assoc key obj)
    ((_ . v) v)
    (_ #f)))

(define (jvector->list value)
  (cond ((vector? value) (vector->list value))
        ((list? value) value)
        (else '())))

(define (run-capture . args)
  (catch #t
    (lambda ()
      (let* ((port (apply open-pipe* OPEN_READ args))
             (out (get-string-all port))
             (status (close-pipe port)))
        (cons (status:exit-val status) (or out ""))))
    (lambda _ #f)))

(define (run-ok . args)
  (zero? (apply system* args)))

(define (basename path)
  (let ((parts (reverse (string-split path #\/))))
    (car (or parts '("" )))))

(define (main args)
  (let* ((dest (if (pair? (cdr args))
                   (cadr args)
                   (string-append (getenv "HOME")
                                  "/.local/share/Steam/compatibilitytools.d")))
         (api "https://api.github.com/repos/CachyOS/proton-cachyos/releases/latest")
         (response
          (match (run-capture "curl" "-fLsS" "-A"
                              "Mozilla/5.0 proton-cachyos" api)
            ((0 . out) (call-with-input-string out json->scm))
            (_ (format (current-error-port) "failed to query latest release~%")
               (exit 1)))))
         (asset
          (find (lambda (item)
                  (let ((name (jref item "name")))
                    (and (string? name)
                         (string-suffix? "-slr-x86_64_v3.tar.xz" name))))
                (jvector->list (jref response "assets")))))
    (if (not asset)
        (begin
          (format (current-error-port) "no x86_64_v3 asset found~%")
          (exit 1))
        (let* ((url (jref asset "browser_download_url"))
               (tmp (match (run-capture "mktemp" "-d")
                      ((0 . out) (string-trim-right out #\newline))
                      (_ (format (current-error-port)
                                 "cannot create temporary directory~%")
                         (exit 1)))))
          (let ((cwd (getcwd)))
            (chdir tmp)
            (unless (run-ok "curl" "-fLsS" "-A"
                            "Mozilla/5.0 proton-cachyos" "-O" url)
              (chdir cwd)
              (format (current-error-port) "failed to download ~a~%" url)
              (exit 1))
            (let* ((archive (basename url))
                   (suffix ".tar.xz")
                   (stem (substring archive 0
                                    (- (string-length archive)
                                       (string-length suffix))))
                   (sum-url (string-append
                             (substring url 0
                                        (- (string-length url)
                                           (string-length suffix)))
                             ".sha512sum"))
                   (sum-file (string-append stem ".sha512sum")))
              (unless (run-ok "curl" "-fLsS" "-A"
                              "Mozilla/5.0 proton-cachyos" "-O" sum-url)
                (chdir cwd)
                (format (current-error-port) "failed to download checksums~%")
                (exit 1))
              (unless (run-ok "sha512sum" "-c" sum-file)
                (chdir cwd)
                (format (current-error-port) "checksum verification failed~%")
                (exit 1))
              (unless (run-ok "mkdir" "-p" dest)
                (chdir cwd)
                (format (current-error-port) "could not create ~a~%" dest)
                (exit 1))
              (unless (run-ok "tar" "-xf" archive "-C" dest)
                (chdir cwd)
                (format (current-error-port) "could not extract archive~%")
                (exit 1)))
            (chdir cwd)
            (run-ok "rm" "-rf" tmp)
            (format #t
                    "Installed into ~a; restart Steam and pick it in Compatibility.~%"
                    dest))))))

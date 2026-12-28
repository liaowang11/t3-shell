;;; t3-shell-usage.el --- T3 usage and account limits -*- lexical-binding: t; -*-

;;; Code:
(require 't3-shell-dashboard)
(require 'calendar)

(defvar-local t3-shell-usage--days 7)
(defvar-local t3-shell-usage--summary nil)
(defvar-local t3-shell-usage--daily nil)

(defun t3-shell-usage--render (result)
  "Show the historical RESULT, marking partial costs and incomplete sources."
  (setq t3-shell-usage--summary result)
  (let ((inhibit-read-only t))
    (t3-shell-redraw (lambda () (get-text-property (point) 't3-shell-usage-row))
      (erase-buffer)
      (t3-shell-usage--insert result))))

(defun t3-shell-usage--insert (result)
  "Insert the totals, rows and limits of RESULT."
  (let ((rows (make-hash-table :test #'equal)) (input 0) (output 0) (cost 0) (saved 0) (unpriced 0))
    (dolist (bucket (alist-get 'buckets result))
      (let* ((totals (alist-get 'totals bucket))
             (in (+ (alist-get 'uncachedInputTokens totals) (alist-get 'cachedInputTokens totals)
                    (alist-get 'cacheCreationTokens totals)))
             (out (alist-get 'outputTokens totals))
             (usd (alist-get 'costUsd bucket))
             (key (if t3-shell-usage--daily (alist-get 'day bucket)
                    (format "%s / %s" (alist-get 'provider bucket) (alist-get 'model bucket))))
             (values (or (gethash key rows) (puthash key (vector 0 0 0 0) rows))))
        (cl-incf input in) (cl-incf output out) (cl-incf cost usd)
        (cl-incf saved (alist-get 'cacheSavingsUsd bucket))
        (cl-incf unpriced (alist-get 'unpricedRecords bucket))
        (cl-incf (aref values 0) in) (cl-incf (aref values 1) out)
        (cl-incf (aref values 2) usd) (cl-incf (aref values 3) (alist-get 'unpricedRecords bucket))))
    (insert (propertize (format "%s – %s  %s\n" (alist-get 'sinceDay result) (alist-get 'untilDay result)
                                (alist-get 'timeZone result)) 'face 'bold)
            (propertize (substitute-command-keys
                         "\\<t3-shell-usage-mode-map>\\[t3-shell-usage-toggle-days] day/model   \\[t3-shell-usage-range] date range\n\n")
                        'face 'shadow)
            (format "%s input  ·  %s output  ·  $%.2f priced  ·  $%.2f cache savings\n"
                    (t3-shell-token-count input) (t3-shell-token-count output) cost saved)
            (format "Pricing %s  ·  %d unpriced records\n" (t3-shell-get result 'pricing 'status) unpriced))
    (dolist (request (alist-get 'accessRequests result))
      (insert (propertize (format "Usage access required for %s" (alist-get 'instanceId request)) 'face 'warning)
              (if (t3-shell-truthy (alist-get 'manage result))
                  (concat "  " (t3-shell-ui-button "Allow" (lambda () (t3-shell-usage--allow request))
                                                   "Let T3 count this provider's use and read its limits"))
                "")
              "\n"))
    (dolist (source (alist-get 'sources result))
      (when (or (not (equal "ok" (alist-get 'status source))) (t3-shell-truthy (alist-get 'refreshing source)))
        (insert (propertize (format "%s  %s  %s\n" (t3-shell-get source 'fingerprint 'provider)
                                    (if (t3-shell-truthy (alist-get 'refreshing source)) "refreshing" (alist-get 'status source))
                                    (or (alist-get 'message source) "")) 'face 'warning))))
    (insert (propertize (format "\n%12s  %12s  %11s   %s\n" "Input" "Output" "Cost USD" (if t3-shell-usage--daily "Day" "Provider / model")) 'face 'bold))
    (dolist (key (if t3-shell-usage--daily (sort (hash-table-keys rows) #'string<)
                   ;; Costliest first; unpriced models by their tokens.
                   (sort (hash-table-keys rows)
                         :key (lambda (key) (pcase-let ((`[,in ,out ,usd ,_] (gethash key rows))) (list usd (+ in out))))
                         :reverse t)))
      (pcase-let ((`[,in ,out ,usd ,unknown] (gethash key rows)) (start (point)))
        (insert (format "%12s  %12s  %10.2f%s   %s\n" (t3-shell-token-count in) (t3-shell-token-count out)
                        usd (if (> unknown 0) "+" " ") key))
        (put-text-property start (point) 't3-shell-usage-row key)))
    (when (zerop (hash-table-count rows)) (insert "No usage reported for this period.\n"))
    (insert (propertize "\nAccount limits\n" 'face 'bold))
    (dolist (notice (alist-get 'notices result)) (insert (propertize (t3-shell--one-line notice) 'face 'warning) "\n"))
    (unless (alist-get 'limits result) (insert "No account limits reported.\n"))
    (dolist (account (alist-get 'limits result))
      (let ((about (delq nil (list (t3-shell-string (alist-get 'plan account))
                                   (and-let* ((source (t3-shell-string (alist-get 'via account)))) (concat "via " source))))))
        (insert (propertize (alist-get 'name account) 'face 'bold) (if about (concat "  " (string-join about " · ")) "") "\n"))
      (when (t3-shell-truthy (alist-get 'needsUsageAccess account)) (insert "  Usage access required\n"))
      (when (t3-shell-truthy (alist-get 'zeroSpendCap account)) (insert "  Zero monthly spend cap\n"))
      (when-let* ((problem (alist-get 'unavailable account)))
        (insert "  " (or (alist-get 'message problem) (alist-get 'reason problem)) "\n"))
      (dolist (window (alist-get 'windows account))
        (let ((percent (alist-get 'usedPercent window)) (reset (t3-shell-time (alist-get 'resetsAt window))))
          (insert (format "  %-20s  %3d%% used%s\n" (alist-get 'label window) (round percent)
                          (if reset (format-time-string "  resets %b %d %H:%M" reset) "")))))
      (dolist (credit (alist-get 'credits account))
        (insert "  " (alist-get 'summary credit)
                (if-let* ((action (t3-shell-string (alist-get 'action credit))))
                    (concat "  " (t3-shell-ui-button action (lambda () (t3-shell-usage--reset account credit))
                                                     "Spend a reset credit; asks first"))
                  "")
                "\n")))))

(defun t3-shell-usage--reset (account credit)
  "Spend CREDIT of ACCOUNT once confirmed."
  (when (t3-shell-dashboard-ask #'yes-or-no-p (format "Use a reset credit of %s?  %s " (alist-get 'name account) (alist-get 'description credit)))
    (t3-shell-usage--change "usage-reset" `((input . ,(alist-get 'input credit))))))

(defun t3-shell-usage--allow (request)
  "Let the server read what the usage access REQUEST names, once confirmed."
  (let ((id (alist-get 'instanceId request)) (paths (alist-get 'paths request)))
    (when (t3-shell-dashboard-ask #'yes-or-no-p (format "Let T3 read the session history and sign-in of %s on the server%s? " id
                                                        (if paths (format " (%s)" (string-join paths ", ")) "")))
      (t3-shell-usage--change "usage-allow" `((instanceId . ,id))))))

(defun t3-shell-usage--change (method params)
  "Send METHOD with PARAMS, say what came of it, and read usage again."
  (message "T3: Working…")
  (t3-shell-dashboard-call method params
                           (lambda (result)
                             (message "%s" (or (t3-shell-string result) "Saved"))
                             (t3-shell-usage-refresh))))

(defun t3-shell-usage-refresh ()
  "Fetch this server's historical consumption and latest account limits."
  (interactive nil t3-shell-usage-mode)
  (t3-shell-dashboard-ensure "a T3 usage view" 't3-shell-usage-mode)
  (let* ((today (calendar-current-date))
         (start (calendar-gregorian-from-absolute (- (calendar-absolute-from-gregorian today) (1- t3-shell-usage--days)))))
    (t3-shell-dashboard-read "usage" `((sinceDay . ,(format "%04d-%02d-%02d" (nth 2 start) (car start) (cadr start)))
                                       (untilDay . ,(format-time-string "%F"))) #'t3-shell-usage--render)))

(defun t3-shell-usage-range (days)
  "Show the last DAYS calendar days, including today."
  (interactive (progn (t3-shell-dashboard-ensure "a T3 usage view" 't3-shell-usage-mode)
                      (list (read-number "Days including today: " t3-shell-usage--days)))
               t3-shell-usage-mode)
  (unless (and (integerp days) (> days 0)) (user-error "Enter a positive number of days"))
  (setq t3-shell-usage--days days)
  (t3-shell-usage-refresh))

(defun t3-shell-usage-toggle-days ()
  "Group the last result by day or by provider and model."
  (interactive nil t3-shell-usage-mode)
  (t3-shell-dashboard-ensure "a T3 usage view" 't3-shell-usage-mode)
  (setq t3-shell-usage--daily (not t3-shell-usage--daily))
  (when t3-shell-usage--summary (t3-shell-usage--render t3-shell-usage--summary)))

(defvar-keymap t3-shell-usage-mode-map
  :parent special-mode-map
  "C-c ." #'t3-shell-actions
  "d" #'t3-shell-usage-toggle-days "r" #'t3-shell-usage-range)
(define-derived-mode t3-shell-usage-mode special-mode "T3 Usage"
  "Usage totals and limits for one server.")
(t3-shell--evil-panel-keys t3-shell-usage-mode-map "d" "r")

;;;###autoload
(defun t3-shell-usage (env)
  "Show usage on ENV, the current buffer's server.
With a prefix argument, choose the server.  Choose a single host to avoid
double-counting shared sources."
  (interactive (list (t3-shell-read-context-environment "Usage on: " current-prefix-arg t)))
  (t3-shell-dashboard-open env "Usage" #'t3-shell-usage-mode #'t3-shell-usage-refresh)
  (t3-shell-usage-refresh))

(provide 't3-shell-usage)
;;; t3-shell-usage.el ends here

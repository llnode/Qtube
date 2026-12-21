/**
 * 24-locale i18n dictionary for @qmart/bug-sdk (covers all 16 Qilo baseline locales
 * plus extended Qmart locales, with ar / ar-SA bidirectional compatibility & RTL flag).
 */

export const BUG_I18N_KEYS: string[] = [
  'app_default',
  'cat_ui',
  'cat_crash',
  'cat_network',
  'cat_performance',
  'cat_feature',
  'cat_other',
  'sev_blocker',
  'sev_high',
  'sev_normal',
  'sev_low',
  'errors_count',
  'events_count',
  'err_max_attachments',
  'err_service_unavailable',
  'err_upload_failed',
  'err_summary_too_short',
  'err_submit_failed',
  'err_not_initialized',
  'err_empty_file',
  'err_file_too_large',
  'err_upload_http',
  'err_submit_http',
  'sheet_title',
  'sheet_subtitle',
  'submitted_title',
  'ticket_id',
  'copied',
  'copy',
  'submitted_desc',
  'done',
  'category_label',
  'severity_label',
  'summary_label',
  'summary_placeholder',
  'desc_placeholder',
  'media_label',
  'media_hint',
  'uploading',
  'add',
  'contact_label',
  'contact_placeholder',
  'attach_diag_label',
  'submitting_btn',
  'uploading_btn',
  'submit_btn',
];

const PACKS: Record<string, string> = {
  'zh-Hans':
    '应用|界面显示|闪退报错|网络加载|卡顿耗电|功能异常|其他建议|阻塞|高|普通|建议|{0} 条异常|{0} 条轨迹|最多可上传 4 个截图或录屏附件|无法连接反馈服务，请检查网络后重试|附件上传失败：{0}|请先填写至少 2 个字的问题简述|提交失败：{0}|反馈服务尚未初始化，请检查网络或配置后重试|所选文件为空，请重新选择|单个附件超过 {0} MB 上限，请压缩或裁剪后重试|附件上传失败 (HTTP {0})|提交失败 (HTTP {0})|反馈问题|提交至 {0} 团队排查 · 支持匿名|反馈已提交|反馈编号|已复制|复制|感谢你的反馈，开发者会尽快排查定位；问题解决后，你上传的截图与录屏将自动清理。|完成|问题类型|影响程度|问题简述|例如：更新界面进度条不动|补充复现步骤、实际表现或期望结果（选填）|截图或录屏|{0}/4 · 修复后自动清理|上传中|添加|联系方式（选填）|邮箱（留空则匿名提交，填写可接收修复通知）|附带设备与日志诊断信息|正在提交…|附件上传中…|提交反馈',
  'zh-Hant':
    '應用程式|介面顯示|閃退報錯|網路載入|卡頓耗電|功能異常|其他建議|阻斷|高|普通|建議|{0} 則異常|{0} 則軌跡|最多可上傳 4 個截圖或螢幕錄影附件|無法連線至意見回饋服務，請檢查網路後重試|附件上傳失敗：{0}|請先填寫至少 2 個字的問題簡述|提交失敗：{0}|意見回饋服務尚未初始化，請檢查網路或設定後重試|所選檔案為空，請重新選擇|單一附件超過 {0} MB 上限，請壓縮或裁切後重試|附件上傳失敗 (HTTP {0})|提交失敗 (HTTP {0})|回報問題|提交至 {0} 團隊排查 · 支援匿名|意見回饋已提交|回報編號|已複製|複製|感謝你的回饋，開發者會盡快排查定位；問題解決後，你上傳的截圖與錄影將自動清理。|完成|問題類型|影響程度|問題簡述|例如：更新介面進度條不動|補充重現步驟、實際表現或預期結果（選填）|截圖或螢幕錄影|{0}/4 · 修復後自動清理|上傳中|新增|聯絡方式（選填）|電子郵件（留空則匿名提交，填寫可接收修復通知）|附帶裝置與日誌診斷資訊|正在提交…|附件上傳中…|提交回饋',
  'en-US':
    'App|UI / Layout|Crash|Network|Performance|Feature|Suggestion|Blocker|High|Normal|Low|{0} errors|{0} events|Up to 4 attachments allowed|Feedback service unavailable. Check network.|Upload failed: {0}|Please enter a short summary (at least 2 characters).|Submit failed: {0}|Feedback service not initialized. Check network or settings.|Selected file is empty. Please choose another.|Attachment exceeds {0} MB limit. Please compress or trim.|Upload failed (HTTP {0})|Submit failed (HTTP {0})|Report an Issue|Sent to {0} team · Anonymous OK|Feedback Submitted|Ticket ID|Copied|Copy|Thank you for helping improve the app. Uploaded screenshots and recordings are stored privately and automatically deleted once resolved.|Done|Category|Severity|Summary|e.g. Update progress bar stops moving|Steps to reproduce, actual vs. expected result (optional)|Screenshots & Video|{0}/4 · Auto-deleted|Uploading|Add|Contact (Optional)|Email for fix updates (leave blank for anonymous)|Attach Device Diagnostics|Submitting…|Uploading Attachment…|Submit Feedback',
  'en-GB':
    'App|UI / Layout|Crash|Network|Performance|Feature|Suggestion|Blocker|High|Normal|Low|{0} errors|{0} events|Up to 4 attachments allowed|Feedback service unavailable. Check network.|Upload failed: {0}|Please enter a short summary (at least 2 characters).|Submit failed: {0}|Feedback service not initialised. Check network or settings.|Selected file is empty. Please choose another.|Attachment exceeds {0} MB limit. Please compress or trim.|Upload failed (HTTP {0})|Submit failed (HTTP {0})|Report an Issue|Sent to {0} team · Anonymous OK|Feedback Submitted|Ticket ID|Copied|Copy|Thank you for helping improve the app. Uploaded screenshots and recordings are stored privately and automatically deleted once resolved.|Done|Category|Severity|Summary|e.g. Update progress bar stops moving|Steps to reproduce, actual vs. expected result (optional)|Screenshots & Video|{0}/4 · Auto-deleted|Uploading|Add|Contact (Optional)|Email for fix updates (leave blank for anonymous)|Attach Device Diagnostics|Submitting…|Uploading Attachment…|Submit Feedback',
  'de-DE':
    'App|Oberfläche|Absturz|Netzwerk|Leistung|Funktion|Vorschlag|Kritisch|Hoch|Normal|Niedrig|{0} Fehler|{0} Ereignisse|Maximal 4 Anhänge erlaubt|Feedback-Dienst nicht erreichbar. Netzwerk prüfen.|Upload fehlgeschlagen: {0}|Bitte eine kurze Zusammenfassung eingeben (mind. 2 Zeichen).|Senden fehlgeschlagen: {0}|Feedback-Dienst nicht initialisiert. Netzwerk prüfen.|Ausgewählte Datei ist leer. Bitte neu wählen.|Anhang überschreitet das Limit von {0} MB.|Upload fehlgeschlagen (HTTP {0})|Senden fehlgeschlagen (HTTP {0})|Problem melden|An {0}-Team senden · Anonym möglich|Feedback gesendet|Ticket-ID|Kopiert|Kopieren|Vielen Dank für dein Feedback. Hochgeladene Screenshots und Videos werden privat gespeichert und nach Behebung automatisch gelöscht.|Fertig|Kategorie|Schweregrad|Zusammenfassung|z. B. Fortschrittsbalken bleibt stehen|Schritte zur Reproduktion, tatsächliches vs. erwartetes Verhalten (optional)|Screenshots & Video|{0}/4 · Auto-Löschung|Wird hochgeladen|Hinzufügen|Kontakt (Optional)|E-Mail für Update-Benachrichtigung (leer lassen für anonym)|Gerätediagnose anhängen|Wird gesendet…|Anhang wird hochgeladen…|Feedback senden',
  'es-ES':
    'App|Interfaz|Cierre|Red|Rendimiento|Función|Sugerencia|Bloqueante|Alta|Normal|Baja|{0} errores|{0} eventos|Máximo 4 archivos adjuntos|Servicio no disponible. Comprueba tu red.|Error al subir: {0}|Introduce un breve resumen (al menos 2 caracteres).|Error al enviar: {0}|Servicio de comentarios no inicializado. Revisa tu red.|El archivo seleccionado está vacío.|El archivo supera el límite de {0} MB.|Error al subir (HTTP {0})|Error al enviar (HTTP {0})|Informar de un problema|Enviado al equipo de {0} · Anónimo permitido|Comentarios enviados|ID de ticket|Copiado|Copiar|Gracias por ayudarnos a mejorar la app. Las capturas y grabaciones se guardan de forma privada y se eliminan automáticamente al resolverse.|Listo|Categoría|Gravedad|Resumen|p. ej., la barra de progreso se detiene|Pasos para reproducir, resultado real y esperado (opcional)|Capturas y vídeo|{0}/4 · Borrado automático|Subiendo|Añadir|Contacto (opcional)|Correo para recibir avisos (déjalo vacío para enviar de forma anónima)|Adjuntar diagnóstico del dispositivo|Enviando…|Subiendo adjunto…|Enviar comentarios',
  'es-419':
    'App|Interfaz|Cierre|Red|Rendimiento|Función|Sugerencia|Bloqueante|Alta|Normal|Baja|{0} errores|{0} eventos|Máximo 4 archivos adjuntos|Servicio no disponible. Revisa tu conexión.|Error al subir: {0}|Ingresa un resumen breve (al menos 2 caracteres).|Error al enviar: {0}|Servicio de comentarios no inicializado. Revisa tu conexión.|El archivo seleccionado está vacío.|El archivo supera el límite de {0} MB.|Error al subir (HTTP {0})|Error al enviar (HTTP {0})|Reportar un problema|Enviado al equipo de {0} · Anónimo permitido|Comentarios enviados|ID de reporte|Copiado|Copiar|Gracias por ayudarnos a mejorar la app. Las capturas y videos se almacenan en privado y se eliminan automáticamente al resolverse.|Listo|Categoría|Gravedad|Resumen|p. ej., la barra de progreso no avanza|Pasos para reproducir, resultado real y esperado (opcional)|Capturas y video|{0}/4 · Borrado automático|Subiendo|Agregar|Contacto (opcional)|Correo para avisos de solución (deja en blanco para anónimo)|Adjuntar diagnóstico del dispositivo|Enviando…|Subiendo adjunto…|Enviar comentarios',
  'fr-FR':
    'App|Interface|Plantage|Réseau|Performance|Fonction|Suggestion|Bloquant|Élevé|Normal|Faible|{0} erreurs|{0} événements|4 pièces jointes maximum autorisées|Service indisponible. Vérifiez votre réseau.|Échec de l’envoi : {0}|Veuillez saisir un bref résumé (2 caractères min.).|Échec de la soumission : {0}|Service de retour non initialisé. Vérifiez le réseau.|Le fichier sélectionné est vide.|La pièce jointe dépasse la limite de {0} Mo.|Échec du téléversement (HTTP {0})|Échec de l’envoi (HTTP {0})|Signaler un problème|Envoyé à l’équipe {0} · Anonyme accepté|Retour envoyé|N° de ticket|Copié|Copier|Merci pour votre aide. Les captures et vidéos sont stockées en toute confidentialité et supprimées automatiquement après résolution.|Terminé|Catégorie|Gravité|Résumé|ex. : la barre de progression reste bloquée|Étapes pour reproduire, résultat constaté et attendu (facultatif)|Captures et vidéos|{0}/4 · Suppression auto|Envoi en cours|Ajouter|Contact (facultatif)|E-mail pour le suivi (laisser vide pour rester anonyme)|Joindre le diagnostic de l’appareil|Envoi…|Envoi de la pièce jointe…|Envoyer le retour',
  'it-IT':
    'App|Interfaccia|Crash|Rete|Prestazioni|Funzione|Suggerimento|Bloccante|Alta|Normale|Bassa|{0} errori|{0} eventi|Massimo 4 allegati consentiti|Servizio non disponibile. Controlla la rete.|Caricamento fallito: {0}|Inserisci un breve riepilogo (almeno 2 caratteri).|Invio fallito: {0}|Servizio feedback non inizializzato. Controlla la rete.|Il file selezionato è vuoto.|L’allegato supera il limite di {0} MB.|Caricamento fallito (HTTP {0})|Invio fallito (HTTP {0})|Segnala un problema|Inviato al team {0} · Anche anonimo|Feedback inviato|ID segnalazione|Copiato|Copia|Grazie per il tuo aiuto. Gli screenshot e i video vengono archiviati privatamente ed eliminati automaticamente a risoluzione completata.|Fatto|Categoria|Gravità|Riepilogo|es. La barra di avanzamento si blocca|Passaggi per riprodurre, risultato ottenuto e atteso (facoltativo)|Screenshot e video|{0}/4 · Eliminazione auto|Caricamento|Aggiungi|Contatto (facoltativo)|Email per aggiornamenti (lascia vuoto per invio anonimo)|Allega diagnostica dispositivo|Invio in corso…|Caricamento allegato…|Invia feedback',
  'ja-JP':
    'アプリ|表示・UI|クラッシュ|通信|動作・電池|機能異常|要望・提案|重大|高|通常|低|{0} 件のエラー|{0} 件の記録|添付は最大 4 件までです|フィードバックサービスに接続できません。通信を確認してください。|アップロード失敗：{0}|概要を 2 文字以上で入力してください|送信失敗：{0}|フィードバックサービスが初期化されていません|選択されたファイルが空です|添付ファイルが {0} MB の上限を超えています|アップロード失敗 (HTTP {0})|送信失敗 (HTTP {0})|問題を報告|{0} チームへ送信 · 匿名可|フィードバックを送信しました|受付番号|コピー済み|コピー|ご報告ありがとうございます。添付されたスクリーンショットや動画は非公開で保管され、解決後に自動削除されます。|完了|カテゴリ|重要度|問題の概要|例：更新の進捗バーが途中で止まる|再現手順、実際の動作や期待される動作（任意）|スクリーンショット・動画|{0}/4 · 解決後自動削除|送信中|追加|連絡先（任意）|メールアドレス（未入力で匿名送信・修正通知受取用）|端末とログの診断情報を添付|送信中…|添付をアップロード中…|フィードバックを送信',
  'ko-KR':
    '앱|화면/UI|충돌|네트워크|성능/배터리|기능 오류|제안|치명적|높음|보통|낮음|오류 {0}건|기록 {0}건|첨부 파일은 최대 4개까지 가능합니다|피드백 서비스에 연결할 수 없습니다. 네트워크를 확인하세요.|업로드 실패: {0}|문제 요약을 2자 이상 입력해 주세요|제출 실패: {0}|피드백 서비스가 초기화되지 않았습니다|선택한 파일이 비어 있습니다|첨부 파일이 {0} MB 제한을 초과했습니다|업로드 실패 (HTTP {0})|제출 실패 (HTTP {0})|문제 신고|{0} 팀으로 전송 · 익명 가능|피드백이 제출되었습니다|접수 번호|복사됨|복사|소중한 제보 감사합니다. 업로드된 스크린샷과 동영상은 비공개로 보관되며 문제 해결 후 자동 삭제됩니다.|완료|문제 유형|심각도|문제 요약|예: 업데이트 진행 표시줄이 멈춤|재현 단계, 실제 동작 및 기대 결과(선택)|스크린샷 및 동영상|{0}/4 · 해결 후 자동 삭제|업로드 중|추가|연락처(선택)|이메일(비워 두면 익명 제출, 입력 시 수정 알림 수신)|기기 및 로그 진단 정보 첨부|제출 중…|첨부 파일 업로드 중…|피드백 제출',
  'nl-NL':
    'App|Interface|Crash|Netwerk|Prestaties|Functie|Suggestie|Blokkerend|Hoog|Normaal|Laag|{0} fouten|{0} meldingen|Maximaal 4 bijlagen toegestaan|Feedbackservice niet beschikbaar. Controleer netwerk.|Uploaden mislukt: {0}|Vul een korte samenvatting in (min. 2 tekens).|Verzenden mislukt: {0}|Feedbackservice niet geïnitialiseerd.|Geselecteerd bestand is leeg.|Bijlage overschrijdt de limiet van {0} MB.|Uploaden mislukt (HTTP {0})|Verzenden mislukt (HTTP {0})|Probleem melden|Verzonden naar team {0} · Anoniem mogelijk|Feedback verzonden|Ticket-ID|Gekopieerd|Kopiëren|Bedankt voor je feedback. Screenshots en video’s worden privé opgeslagen en automatisch verwijderd zodra het probleem is opgelost.|Klaar|Categorie|Ernst|Samenvatting|bijv. Voortgangsbalk blijft hangen|Stappen om te reproduceren, werkelijk vs. verwacht resultaat (optioneel)|Screenshots en video|{0}/4 · Automatisch gewist|Uploaden|Toevoegen|Contact (optioneel)|E-mail voor updates (leeg laten voor anoniem)|Apparaatdiagnose bijvoegen|Verzenden…|Bijlage uploaden…|Feedback verzenden',
  'pl-PL':
    'Aplikacja|Interfejs|Awaria|Sieć|Wydajność|Funkcja|Sugestia|Blokujący|Wysoki|Zwykły|Niski|{0} błędów|{0} zdarzeń|Maksymalnie 4 załączniki|Usługa zgłoszeń niedostępna. Sprawdź sieć.|Przesyłanie nie powiodło się: {0}|Wpisz krótki opis (co najmniej 2 znaki).|Wysyłanie nie powiodło się: {0}|Usługa zgłoszeń nie została zainicjalizowana.|Wybrany plik jest pusty.|Załącznik przekracza limit {0} MB.|Błąd przesyłania (HTTP {0})|Błąd wysyłania (HTTP {0})|Zgłoś problem|Wysłane do zespołu {0} · Możliwie anonimowo|Zgłoszenie wysłane|ID zgłoszenia|Skopiowano|Kopiuj|Dziękujemy za zgłoszenie. Zrzuty ekranu i nagrania są przechowywane prywatnie i automatycznie usuwane po rozwiązaniu problemu.|Gotowe|Kategoria|Priorytet|Podsumowanie|np. Pasek postępu aktualizacji zatrzymuje się|Kroki odtworzenia, faktyczny i oczekiwany wynik (opcjonalnie)|Zrzuty ekranu i wideo|{0}/4 · Auto-usuwanie|Przesyłanie|Dodaj|Kontakt (opcjonalnie)|E-mail do powiadomień (puste = anonimowo)|Dołącz diagnostykę urządzenia|Wysyłanie…|Przesyłanie załącznika…|Wyślij zgłoszenie',
  'pt-PT':
    'App|Interface|Falha|Rede|Desempenho|Função|Sugestão|Bloqueante|Alta|Normal|Baixa|{0} erros|{0} eventos|Máximo de 4 anexos permitidos|Serviço indisponível. Verifique a rede.|Falha no envio: {0}|Introduza um resumo curto (pelo menos 2 carateres).|Falha ao submeter: {0}|Serviço de feedback não inicializado.|O ficheiro selecionado está vazio.|O anexo excede o limite de {0} MB.|Falha ao carregar (HTTP {0})|Falha ao submeter (HTTP {0})|Comunicar problema|Enviado à equipa {0} · Anónimo aceite|Feedback enviado|ID do registo|Copiado|Copiar|Obrigado por ajudar a melhorar a app. As capturas e gravações são guardadas em privado e eliminadas automaticamente após resolução.|Concluir|Categoria|Gravidade|Resumo|ex.: a barra de progresso parou|Passos para reproduzir, resultado atual e esperado (opcional)|Capturas e vídeo|{0}/4 · Eliminação automática|A carregar|Adicionar|Contacto (opcional)|E-mail para notificações (vazio para anónimo)|Anexar diagnóstico do dispositivo|A enviar…|A carregar anexo…|Enviar feedback',
  'pt-BR':
    'App|Interface|Travamento|Rede|Desempenho|Recurso|Sugestão|Bloqueador|Alta|Normal|Baixa|{0} erros|{0} eventos|Máximo de 4 anexos permitidos|Serviço indisponível. Verifique sua rede.|Falha no envio: {0}|Digite um resumo curto (mínimo de 2 caracteres).|Falha ao enviar: {0}|Serviço de feedback não inicializado.|O arquivo selecionado está vazio.|O anexo excede o limite de {0} MB.|Falha no upload (HTTP {0})|Falha no envio (HTTP {0})|Relatar um problema|Enviado à equipe {0} · Anônimo aceito|Feedback enviado|ID do ticket|Copiado|Copiar|Obrigado por ajudar a melhorar o app. Capturas de tela e vídeos ficam em sigilo e são excluídos automaticamente após a correção.|Concluir|Categoria|Gravidade|Resumo|ex.: a barra de progresso parou|Etapas para reproduzir, resultado atual e esperado (opcional)|Capturas e vídeo|{0}/4 · Exclusão automática|Enviando|Adicionar|Contato (opcional)|E-mail para avisos (deixe em branco para anônimo)|Anexar diagnóstico do dispositivo|Enviando…|Enviando anexo…|Enviar feedback',
  'ru-RU':
    'Приложение|Интерфейс|Сбой|Сеть|Производительность|Функция|Предложение|Критично|Высокий|Обычный|Низкий|Ошибок: {0}|Событий: {0}|Можно загрузить до 4 вложений|Сервис обратной связи недоступен. Проверьте сеть.|Ошибка загрузки: {0}|Введите краткое описание (минимум 2 символа).|Ошибка отправки: {0}|Сервис обратной связи не инициализирован.|Выбранный файл пуст.|Размер вложения превышает лимит {0} МБ.|Ошибка загрузки (HTTP {0})|Ошибка отправки (HTTP {0})|Сообщить о проблеме|Команде {0} · Можно анонимно|Отзыв отправлен|Номер обращения|Скопировано|Копировать|Спасибо за обратную связь. Скриншоты и видео хранятся конфиденциально и автоматически удаляются после исправления.|Готово|Категория|Важность|Краткое описание|Например: зависает индикатор обновления|Шаги воспроизведения, фактический и ожидаемый результат (необязательно)|Скриншоты и видео|{0}/4 · Автоудаление|Загрузка|Добавить|Контакты (необязательно)|E-mail для уведомлений (оставьте пустым для анонимности)|Прикрепить диагностику устройства|Отправка…|Загрузка вложения…|Отправить отзыв',
  'tr-TR':
    'Uygulama|Arayüz|Çökme|Ağ|Performans|Özellik|Öneri|Engelleyici|Yüksek|Normal|Düşük|{0} hata|{0} kayıt|En fazla 4 ek yüklenebilir|Geri bildirim hizmetine erişilemiyor. Ağı kontrol edin.|Yükleme başarısız: {0}|Lütfen en az 2 karakterlik kısa bir özet girin.|Gönderme başarısız: {0}|Geri bildirim hizmeti başlatılmadı. Ağı kontrol edin.|Seçilen dosya boş.|Ek dosya {0} MB sınırını aşıyor.|Yükleme başarısız (HTTP {0})|Gönderme başarısız (HTTP {0})|Sorun Bildir|{0} ekibine gönderilir · Anonim olabilir|Geri Bildirim Gönderildi|Kayıt No|Kopyalandı|Kopyala|Geri bildiriminiz için teşekkürler. Yüklenen ekran görüntüleri ve videolar gizli tutulur ve sorun çözüldüğünde otomatik silinir.|Tamam|Kategori|Önem Derecesi|Özet|ör. Güncelleme ilerleme çubuğu duruyor|Tekrarlama adımları, mevcut ve beklenen sonuç (isteğe bağlı)|Ekran Görüntüsü ve Video|{0}/4 · Otomatik silinir|Yükleniyor|Ekle|İletişim (İsteğe Bağlı)|Düzeltme bildirimleri için e-posta (anonim için boş bırakın)|Cihaz Tanılama Bilgilerini Ekle|Gönderiliyor…|Ek Yükleniyor…|Geri Bildirim Gönder',
  'ar-SA':
    'التطبيق|الواجهة|تعطل|الشبكة|الأداء|الميزة|اقتراح|حرج|مرتفع|عادي|منخفض|{0} أخطاء|{0} أحداث|الحد الأقصى 4 مرفقات|خدمة الملاحظات غير متاحة. تحقق من الشبكة.|فشل الرفع: {0}|يرجى كتابة ملخص قصير (حرفان على الأقل).|فشل الإرسال: {0}|خدمة الملاحظات غير مهيأة. تحقق من الشبكة.|الملف المحدد فارغ.|يتجاوز المرفق الحد الأقصى {0} ميجابايت.|فشل الرفع (HTTP {0})|فشل الإرسال (HTTP {0})|الإبلاغ عن مشكلة|يُرسل إلى فريق {0} · يمكن الإرسال بشكل مجهول|تم إرسال الملاحظات|رقم البلاغ|تم النسخ|نسخ|شكراً لمساعدتنا في تحسين التطبيق. تُحفظ لقطات الشاشة والتسجيلات بخصوصية وتُحذف تلقائياً بعد حل المشكلة.|تم|الفئة|الأهمية|ملخص المشكلة|مثال: توقف شريط تقدم التحديث|خطوات إعادة الإنتاج والنتيجة الفعلية والمتوقعة (اختياري)|لقطات شاشة وفيديو|{0}/4 · حذف تلقائي|جاري الرفع|إضافة|جهة الاتصال (اختياري)|البريد الإلكتروني لتحديثات الإصلاح (اتركه فارغاً للإرسال كمجهول)|إرفاق تشخيصات الجهاز|جاري الإرسال…|جاري رفع المرفق…|إرسال الملاحظات',
  'id-ID':
    'Aplikasi|Tampilan|Crash|Jaringan|Performa|Fitur|Saran|Kritis|Tinggi|Normal|Rendah|{0} galat|{0} catatan|Maksimal 4 lampiran|Layanan umpan balik tidak tersedia. Cek jaringan.|Gagal mengunggah: {0}|Masukkan ringkasan singkat (minimal 2 karakter).|Gagal mengirim: {0}|Layanan umpan balik belum siap.|File yang dipilih kosong.|Lampiran melebihi batas {0} MB.|Gagal mengunggah (HTTP {0})|Gagal mengirim (HTTP {0})|Laporkan Masalah|Dikirim ke tim {0} · Anonim diperbolehkan|Umpan Balik Terkirim|ID Tiket|Disalin|Salin|Terima kasih atas masukan Anda. Tangkapan layar dan video disimpan secara pribadi dan dihapus otomatis setelah selesai.|Selesai|Kategori|Tingkat Dampak|Ringkasan|mis. Bilah progres pembaruan berhenti|Langkah reproduksi, hasil aktual vs. diharapkan (opsional)|Tangkapan Layar & Video|{0}/4 · Dihapus otomatis|Mengunggah|Tambah|Kontak (Opsional)|Email untuk info perbaikan (kosongkan untuk anonim)|Lampirkan Diagnostik Perangkat|Mengirim…|Mengunggah Lampiran…|Kirim Umpan Balik',
  'vi-VN':
    'Ứng dụng|Giao diện|Đóng đột ngột|Mạng|Hiệu năng|Tính năng|Góp ý|Nghiêm trọng|Cao|Bình thường|Thấp|{0} lỗi|{0} sự kiện|Tối đa 4 tệp đính kèm|Không thể kết nối dịch vụ phản hồi. Kiểm tra mạng.|Tải lên thất bại: {0}|Vui lòng nhập tóm tắt ngắn (ít nhất 2 ký tự).|Gửi thất bại: {0}|Dịch vụ phản hồi chưa được khởi tạo.|Tệp đã chọn bị trống.|Tệp vượt quá giới hạn {0} MB.|Tải lên thất bại (HTTP {0})|Gửi thất bại (HTTP {0})|Báo cáo sự cố|Gửi đến đội ngũ {0} · Hỗ trợ ẩn danh|Đã gửi phản hồi|Mã phiếu|Đã sao chép|Sao chép|Cảm ơn bạn đã góp ý. Ảnh chụp màn hình và video được lưu trữ riêng tư và tự động xóa sau khi khắc phục.|Xong|Danh mục|Mức độ|Tóm tắt sự cố|VD: Thanh tiến trình cập nhật bị đứng|Các bước tái hiện, kết quả thực tế và mong muốn (tùy chọn)|Ảnh chụp & Video|{0}/4 · Tự động xóa|Đang tải lên|Thêm|Liên hệ (Tùy chọn)|Email nhận thông báo sửa lỗi (để trống để gửi ẩn danh)|Đính kèm chẩn đoán thiết bị|Đang gửi…|Đang tải tệp…|Gửi phản hồi',
  'th-TH':
    'แอป|หน้าตา UI|แอปเด้ง|เครือข่าย|ประสิทธิภาพ|ฟีเจอร์|ข้อเสนอแนะ|วิกฤต|สูง|ปกติ|ต่ำ|{0} ข้อผิดพลาด|{0} บันทึก|แนบได้สูงสุด 4 ไฟล์|ไม่สามารถเชื่อมต่อบริการแจ้งปัญหาได้ โปรดตรวจสอบเครือข่าย|อัปโหลดล้มเหลว: {0}|กรุณากรอกสรุปปัญหาอย่างน้อย 2 ตัวอักษร|ส่งไม่สำเร็จ: {0}|ยังไม่ได้เริ่มต้นบริการแจ้งปัญหา|ไฟล์ที่เลือกว่างเปล่า|ไฟล์แนบเกินขนาดสูงสุด {0} MB|อัปโหลดล้มเหลว (HTTP {0})|ส่งไม่สำเร็จ (HTTP {0})|แจ้งปัญหา|ส่งถึงทีม {0} · ส่งแบบไม่ระบุตัวตนได้|ส่งรายงานแล้ว|หมายเลขเคส|คัดลอกแล้ว|คัดลอก|ขอบคุณสำหรับข้อมูล ภาพหน้าจอและวิดีโอจะถูกเก็บเป็นความลับและลบอัตโนมัติเมื่อแก้ไขแล้ว|เสร็จสิ้น|ประเภทปัญหา|ความรุนแรง|สรุปปัญหา|เช่น แถบอัปเดตค้างไม่ขยับ|ขั้นตอนการเกิดปัญหา ผลที่พบ และผลที่คาดหวัง (ไม่บังคับ)|ภาพหน้าจอและวิดีโอ|{0}/4 · ลบอัตโนมัติ|กำลังอัปโหลด|เพิ่ม|ช่องทางติดต่อ (ไม่บังคับ)|อีเมลสำหรับรับแจ้งการแก้ไข (เว้นว่างเพื่อไม่ระบุตัวตน)|แนบข้อมูลวินิจฉัยอุปกรณ์|กำลังส่ง…|กำลังอัปโหลดไฟล์แนบ…|ส่งรายงานปัญหา',
  'ms-MY':
    'Aplikasi|Antara Muka|Ranap|Rangkaian|Prestasi|Ciri|Cadangan|Kritikal|Tinggi|Biasa|Rendah|{0} ralat|{0} rekod|Maksimum 4 lampiran dibenarkan|Perkhidmatan maklum balas tidak tersedia. Semak rangkaian.|Muat naik gagal: {0}|Sila masukkan ringkasan pendek (sekurang-kurangnya 2 aksara).|Gagal menghantar: {0}|Perkhidmatan maklum balas belum dimulakan.|Fail yang dipilih kosong.|Lampiran melebihi had {0} MB.|Muat naik gagal (HTTP {0})|Gagal menghantar (HTTP {0})|Laporkan Masalah|Dihantar kepada pasukan {0} · Tanpa nama dibenarkan|Maklum Balas Dihantar|ID Tiket|Disalin|Salin|Terima kasih atas maklum balas anda. Tangkapan skrin dan video disimpan secara peribadi dan dipadam secara automatik selepas selesai.|Selesai|Kategori|Tahap Impak|Ringkasan|cth. Bar kemajuan kemas kini terhenti|Langkah ulang semula, hasil sebenar dan dijangka (pilihan)|Tangkapan Skrin & Video|{0}/4 · Dipadam automatik|Memuat naik|Tambah|Hubungan (Pilihan)|E-mel untuk notifikasi pembaikan (kosongkan jika tanpa nama)|Lampirkan Diagnostik Peranti|Menghantar…|Memuat Naik Lampiran…|Hantar Maklum Balas',
  'fil-PH':
    'App|UI / Layout|Pag-crash|Network|Performance|Feature|Mungkahi|Kritikal|Mataas|Normal|Mababa|{0} error|{0} kaganapan|Hanggang 4 na attachment lang ang pinapayagan|Hindi makakonekta sa serbisyo ng feedback. Suriin ang network.|Nabigo ang pag-upload: {0}|Maglagay ng maikling buod (hindi bababa sa 2 karakter).|Nabigo ang pagpapadala: {0}|Hindi pa handa ang serbisyo ng feedback.|Walang laman ang napiling file.|Lumampas ang attachment sa limitasyong {0} MB.|Nabigo ang pag-upload (HTTP {0})|Nabigo ang pagpapadala (HTTP {0})|Mag-ulat ng Isyu|Ipapadala sa {0} team · Pwedeng anonymous|Naipadala na ang Feedback|Ticket ID|Nakopya|Kopyahin|Salamat sa iyong tulong. Ang mga screenshot at video ay nakatago nang pribado at awtomatikong buburahin kapag naayos na.|Tapos|Kategorya|Lala|Buod|hal. Huminto ang progress bar ng update|Mga hakbang upang maulit, aktwal at inaasahang resulta (opsyonal)|Mga Screenshot at Video|{0}/4 · Awtomatikong binubura|Nag-a-upload|Magdagdag|Kontak (Opsyonal)|Email para sa update (iwanang blangko kung anonymous)|Ilakip ang Diagnostics ng Device|Ipinapadala…|Ina-upload ang Attachment…|Ipadala ang Feedback',
  'sw':
    'Programu|Muonekano|Kuzima Ghafla|Mtandao|Utendaji|Kipengele|Pendekezo|Muhimu Sana|Juu|Kawaida|Chini|Makosa {0}|Matukio {0}|Viambatisho visizidi 4|Huduma ya maoni haipatikani. Kagua mtandao.|Imeshindwa kupakia: {0}|Tafadhali weka muhtasari mfupi (angalau herufi 2).|Imeshindwa kutuma: {0}|Huduma ya maoni haijaanzishwa.|Faili lililochaguliwa ni tupu.|Kiambatisho kinazidi kikomo cha {0} MB.|Imeshindwa kupakia (HTTP {0})|Imeshindwa kutuma (HTTP {0})|Ripoti Tatizo|Inatumwa kwa timu ya {0} · Bila jina inaruhusiwa|Maoni Yametumwa|Namba ya Tiketi|Imenakiliwa|Nakili|Asante kwa maoni yako. Picha na video za skrini huhifadhiwa kwa faragha na kufutwa kiotomatiki baada ya kutatuliwa.|Maliza|Kategoria|Ukali|Muhtasari|mf. Mstari wa sasisho umekwama|Hatua za kurudia, matokeo halisi na yanayotarajiwa (hiari)|Picha za Skrini na Video|{0}/4 · Hufutwa kiotomatiki|Inapakia|Ongeza|Mawasiliano (Hiari)|Barua pepe kwa taarifa za marekebisho (acha wazi bila jina)|Ambatanisha Uchunguzi wa Kifaa|Inatuma…|Inapakia Kiambatisho…|Tuma Maoni',
};

const PARSED: Map<string, Map<string, string>> = new Map<string, Map<string, string>>();

function ensureParsed(): void {
  if (PARSED.size > 0) {
    return;
  }
  const tags = Object.keys(PACKS);
  for (let i = 0; i < tags.length; i++) {
    const tag = tags[i];
    const parts = PACKS[tag].split('|');
    const dict = new Map<string, string>();
    for (let k = 0; k < BUG_I18N_KEYS.length; k++) {
      dict.set(BUG_I18N_KEYS[k], parts[k] ?? BUG_I18N_KEYS[k]);
    }
    PARSED.set(tag, dict);
  }
}

export function normalizeBugLocale(raw: string): string {
  ensureParsed();
  const clean = (raw || '').trim().replace(/_/g, '-');
  if (clean.length === 0) {
    return 'en-US';
  }
  const lower = clean.toLowerCase();
  const parts = lower.split('-');
  const lang = parts[0];

  if (lang === 'zh') {
    if (
      parts.includes('hant') ||
      (!parts.includes('hans') && (parts.includes('tw') || parts.includes('hk') || parts.includes('mo')))
    ) {
      return 'zh-Hant';
    }
    return 'zh-Hans';
  }
  if (lang === 'en') {
    return parts.includes('gb') ? 'en-GB' : 'en-US';
  }
  if (lang === 'es') {
    return (parts.includes('419') || parts.includes('mx') || parts.includes('ar') || parts.includes('co') || parts.includes('cl'))
      ? 'es-419'
      : 'es-ES';
  }
  if (lang === 'pt') {
    return parts.includes('br') ? 'pt-BR' : 'pt-PT';
  }
  if (lang === 'ar') {
    return 'ar-SA';
  }

  const tags = Object.keys(PACKS);
  for (let i = 0; i < tags.length; i++) {
    const t = tags[i];
    if (t.toLowerCase() === lower || t.toLowerCase().startsWith(`${lang}-`)) {
      return t;
    }
  }
  return 'en-US';
}

export function isBugSdkRtlLocale(raw: string): boolean {
  return normalizeBugLocale(raw) === 'ar-SA';
}

export function bugT(locale: string, key: string, arg0: string = ''): string {
  ensureParsed();
  const resolved = normalizeBugLocale(locale);
  const dict = PARSED.get(resolved) ?? PARSED.get('en-US');
  let text = dict?.get(key) ?? PARSED.get('en-US')?.get(key) ?? key;
  if (arg0.length > 0) {
    text = text.replace('{0}', arg0);
  }
  return text;
}

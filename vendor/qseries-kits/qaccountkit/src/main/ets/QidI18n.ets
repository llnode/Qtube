import { i18n } from '@kit.LocalizationKit';
import { resolveAppLocale } from '@qseries/qlocalizationkit';

const SUPPORTED_TAGS: string[] = [
  'zh-Hans', 'zh-Hant', 'en-US', 'en-GB', 'de-DE', 'es-ES', 'fr-FR', 'it-IT',
  'ja-JP', 'ko-KR', 'nl-NL', 'pl-PL', 'pt-PT', 'ru-RU', 'tr-TR', 'ar-SA',
];

const KEYS: string[] = [
  'vault_login_required',
  'vault_http_failed',
  'qr_invalid',
  'qr_login_before_scan',
  'qr_parse_failed',
  'qr_default_app_name',
  'qr_session_expired',
  'qr_confirm_failed',
  'iap_no_checkout_url',
  'iap_qmart_pay_missing',
  'iap_change_plan_failed',
  'iap_update_renewal_failed',
  'iap_no_portal_url',
  'iap_login_required',
  'iap_non_json_response',
];

const PACKS: Record<string, string> = {
  'zh-Hans':
    '请先登录 QID 账号后再访问加密服务器配置|QID Cloud Vault 请求失败 (HTTP {0})|未识别到有效的 QID 登录二维码|请先在当前设备登录 QID 后再扫码|无法解析二维码登录信息|QID 应用|QID 登录会话已失效，请重新登录当前设备|扫码确认失败|未获取到有效的 Stripe Checkout 链接|当前设备未安装支持 Qmart Pay 的新版 Qmart，请先安装或更新 Qmart 后再完成购买|切换订阅方案失败|更新自动续费状态失败|未获取到账单管理页链接|请先登录 QID 账号后再操作订阅|服务端返回非 JSON 响应 (HTTP {0})',
  'zh-Hant':
    '請先登入 QID 帳號後再存取加密伺服器設定|QID Cloud Vault 請求失敗 (HTTP {0})|未識別到有效的 QID 登入 QR Code|請先在目前裝置登入 QID 後再掃碼|無法解析 QR Code 登入資訊|QID 應用|QID 登入工作階段已失效，請重新登入目前裝置|掃碼確認失敗|未取得有效的 Stripe Checkout 連結|目前裝置未安裝支援 Qmart Pay 的新版 Qmart，請先安裝或更新 Qmart 後再完成購買|切換訂閱方案失敗|更新自動續訂狀態失敗|未取得帳單管理頁連結|請先登入 QID 帳號後再操作訂閱|伺服器傳回非 JSON 回應 (HTTP {0})',
  'en-US':
    'Sign in to your QID account to access encrypted server settings|QID Cloud Vault request failed (HTTP {0})|No valid QID sign-in QR code detected|Sign in to QID on this device before scanning|Unable to parse QR sign-in details|QID App|QID session expired. Please sign in again on this device.|QR sign-in confirmation failed|Did not receive a valid Stripe Checkout link|A newer Qmart version supporting Qmart Pay is not installed on this device. Install or update Qmart to complete checkout.|Failed to change subscription plan|Failed to update auto-renewal status|Did not receive a billing portal link|Sign in to your QID account to manage subscriptions|Server returned a non-JSON response (HTTP {0})',
  'en-GB':
    'Sign in to your QID account to access encrypted server settings|QID Cloud Vault request failed (HTTP {0})|No valid QID sign-in QR code detected|Sign in to QID on this device before scanning|Unable to parse QR sign-in details|QID App|QID session expired. Please sign in again on this device.|QR sign-in confirmation failed|Did not receive a valid Stripe Checkout link|A newer Qmart version supporting Qmart Pay is not installed on this device. Install or update Qmart to complete checkout.|Failed to change subscription plan|Failed to update auto-renewal status|Did not receive a billing portal link|Sign in to your QID account to manage subscriptions|Server returned a non-JSON response (HTTP {0})',
  'de-DE':
    'Melden Sie sich mit Ihrem QID-Konto an, um auf verschlüsselte Servereinstellungen zuzugreifen|QID Cloud Vault-Anfrage fehlgeschlagen (HTTP {0})|Kein gültiger QID-Anmelde-QR-Code erkannt|Melden Sie sich vor dem Scannen auf diesem Gerät bei QID an|QR-Anmeldeinformationen konnten nicht gelesen werden|QID-App|QID-Sitzung abgelaufen. Bitte melden Sie sich auf diesem Gerät erneut an.|Bestätigung der QR-Anmeldung fehlgeschlagen|Keinen gültigen Stripe-Checkout-Link erhalten|Eine aktuelle Qmart-Version mit Qmart Pay ist nicht installiert. Installieren oder aktualisieren Sie Qmart, um den Kauf abzuschließen.|Abo-Plan konnte nicht gewechselt werden|Status der automatischen Verlängerung konnte nicht aktualisiert werden|Keinen Link zum Abrechnungsportal erhalten|Melden Sie sich mit Ihrem QID-Konto an, um Abonnements zu verwalten|Server hat keine JSON-Antwort zurückgegeben (HTTP {0})',
  'es-ES':
    'Inicia sesión en tu cuenta QID para acceder a la configuración cifrada del servidor|Error en la solicitud a QID Cloud Vault (HTTP {0})|No se ha detectado un código QR de inicio de sesión QID válido|Inicia sesión en QID en este dispositivo antes de escanear|No se pudo analizar la información del código QR|App QID|La sesión de QID ha caducado. Vuelve a iniciar sesión en este dispositivo.|Error al confirmar el inicio de sesión por QR|No se recibió un enlace válido de Stripe Checkout|No hay una versión compatible de Qmart con Qmart Pay instalada. Instala o actualiza Qmart para completar la compra.|No se pudo cambiar el plan de suscripción|No se pudo actualizar la renovación automática|No se recibió el enlace del portal de facturación|Inicia sesión en tu cuenta QID para gestionar suscripciones|El servidor devolvió una respuesta no JSON (HTTP {0})',
  'fr-FR':
    'Connectez-vous à votre compte QID pour accéder à la configuration serveur chiffrée|Échec de la requête QID Cloud Vault (HTTP {0})|Aucun QR code de connexion QID valide détecté|Connectez-vous à QID sur cet appareil avant de scanner|Impossible d’analyser les informations de connexion QR|Application QID|Session QID expirée. Veuillez vous reconnecter sur cet appareil.|Échec de la confirmation par QR code|Aucun lien Stripe Checkout valide reçu|Une version récente de Qmart compatible Qmart Pay n’est pas installée. Installez ou mettez à jour Qmart pour finaliser l’achat.|Échec du changement de formule d’abonnement|Échec de la mise à jour du renouvellement automatique|Aucun lien vers le portail de facturation reçu|Connectez-vous à votre compte QID pour gérer les abonnements|Le serveur a renvoyé une réponse non JSON (HTTP {0})',
  'it-IT':
    'Accedi al tuo account QID per consultare la configurazione crittografata del server|Richiesta QID Cloud Vault non riuscita (HTTP {0})|Nessun codice QR di accesso QID valido rilevato|Accedi a QID su questo dispositivo prima di scansionare|Impossibile analizzare i dati di accesso QR|App QID|Sessione QID scaduta. Accedi nuovamente su questo dispositivo.|Conferma di accesso QR non riuscita|Link Stripe Checkout valido non ricevuto|Una versione recente di Qmart con supporto Qmart Pay non è installata. Installa o aggiorna Qmart per completare l’acquisto.|Impossibile cambiare piano di abbonamento|Impossibile aggiornare lo stato del rinnovo automatico|Link al portale di fatturazione non ricevuto|Accedi al tuo account QID per gestire gli abbonamenti|Il server ha restituito una risposta non JSON (HTTP {0})',
  'ja-JP':
    '暗号化サーバー設定にアクセスするには QID アカウントにログインしてください|QID Cloud Vault リクエストに失敗しました (HTTP {0})|有効な QID ログイン用 QR コードが検出されませんでした|スキャンする前にこの端末で QID にログインしてください|QR コードのログイン情報を解析できません|QID アプリ|QID セッションの有効期限が切れました。この端末で再ログインしてください。|QR ログインの確認に失敗しました|有効な Stripe Checkout リンクを取得できませんでした|Qmart Pay 対応の最新 Qmart がインストールされていません。購入を完了するには Qmart をインストールまたは更新してください。|サブスクリプションプランの変更に失敗しました|自動更新状態の更新に失敗しました|請求管理ポータルのリンクを取得できませんでした|サブスクリプションを操作するには QID アカウントにログインしてください|サーバーが JSON 以外の応答を返しました (HTTP {0})',
  'ko-KR':
    '암호화된 서버 설정에 접근하려면 QID 계정에 로그인하세요|QID Cloud Vault 요청 실패 (HTTP {0})|유효한 QID 로그인 QR 코드를 인식하지 못했습니다|스캔하기 전에 이 기기에서 QID에 로그인하세요|QR 코드 로그인 정보를 분석할 수 없습니다|QID 앱|QID 로그인 세션이 만료되었습니다. 이 기기에서 다시 로그인하세요.|QR 로그인 확인 실패|유효한 Stripe Checkout 링크를 받지 못했습니다|Qmart Pay를 지원하는 최신 Qmart가 설치되어 있지 않습니다. 결제를 완료하려면 Qmart를 설치하거나 업데이트하세요.|구독 요금제 변경 실패|자동 갱신 상태 업데이트 실패|결제 관리 포털 링크를 받지 못했습니다|구독을 관리하려면 QID 계정에 로그인하세요|서버가 JSON이 아닌 응답을 반환했습니다 (HTTP {0})',
  'nl-NL':
    'Log in met je QID-account om versleutelde serverinstellingen te openen|QID Cloud Vault-verzoek mislukt (HTTP {0})|Geen geldige QID-inlog-QR-code herkend|Log eerst in bij QID op dit apparaat voordat je scant|Kan QR-inloggegevens niet verwerken|QID-app|QID-sessie verlopen. Log opnieuw in op dit apparaat.|Bevestiging van QR-login mislukt|Geen geldige Stripe Checkout-link ontvangen|Een nieuwere Qmart-versie met Qmart Pay is niet geïnstalleerd. Installeer of werk Qmart bij om de aankoop te voltooien.|Abonnementsplan wijzigen mislukt|Automatische verlenging bijwerken mislukt|Geen link voor factureringsportaal ontvangen|Log in met je QID-account om abonnementen te beheren|Server gaf een niet-JSON-antwoord terug (HTTP {0})',
  'pl-PL':
    'Zaloguj się na konto QID, aby uzyskać dostęp do zaszyfrowanej konfiguracji serwera|Żądanie QID Cloud Vault nie powiodło się (HTTP {0})|Nie rozpoznano prawidłowego kodu QR logowania QID|Zaloguj się do QID na tym urządzeniu przed skanowaniem|Nie można odczytać danych logowania z kodu QR|Aplikacja QID|Sesja QID wygasła. Zaloguj się ponownie na tym urządzeniu.|Potwierdzenie logowania QR nie powiodło się|Nie otrzymano prawidłowego linku Stripe Checkout|Na tym urządzeniu nie ma nowszej wersji Qmart obsługującej Qmart Pay. Zainstaluj lub zaktualizuj Qmart, aby dokończyć zakup.|Nie udało się zmienić planu subskrypcji|Nie udało się zaktualizować stanu automatycznego odnawiania|Nie otrzymano linku do portalu rozliczeń|Zaloguj się na konto QID, aby zarządzać subskrypcjami|Serwer zwrócił odpowiedź inną niż JSON (HTTP {0})',
  'pt-PT':
    'Inicie sessão na sua conta QID para aceder às definições encriptadas do servidor|Falha no pedido QID Cloud Vault (HTTP {0})|Não foi detetado um código QR de início de sessão QID válido|Inicie sessão no QID neste dispositivo antes de ler o código|Não foi possível analisar os dados de início de sessão QR|App QID|A sessão QID expirou. Inicie sessão novamente neste dispositivo.|Falha ao confirmar o início de sessão por QR|Não foi obtida uma ligação Stripe Checkout válida|Uma versão mais recente do Qmart compatível com Qmart Pay não está instalada. Instale ou atualize o Qmart para concluir a compra.|Falha ao alterar o plano de subscrição|Falha ao atualizar o estado de renovação automática|Não foi obtida uma ligação do portal de faturação|Inicie sessão na sua conta QID para gerir subscrições|O servidor devolveu uma resposta não JSON (HTTP {0})',
  'ru-RU':
    'Войдите в аккаунт QID для доступа к зашифрованной конфигурации сервера|Ошибка запроса QID Cloud Vault (HTTP {0})|Не распознан действительный QR-код входа QID|Сначала войдите в QID на этом устройстве перед сканированием|Не удалось разобрать данные входа из QR-кода|Приложение QID|Сессия QID истекла. Войдите снова на этом устройстве.|Ошибка подтверждения входа по QR-коду|Не получена действительная ссылка Stripe Checkout|На устройстве не установлена актуальная версия Qmart с поддержкой Qmart Pay. Установите или обновите Qmart для завершения покупки.|Не удалось сменить тариф подписки|Не удалось обновить статус автопродления|Не получена ссылка на портал оплаты|Войдите в аккаунт QID для управления подписками|Сервер вернул не-JSON ответ (HTTP {0})',
  'tr-TR':
    'Şifreli sunucu ayarlarına erişmek için QID hesabınızla giriş yapın|QID Cloud Vault isteği başarısız oldu (HTTP {0})|Geçerli bir QID giriş QR kodu algılanmadı|Taramadan önce bu cihazda QID hesabınıza giriş yapın|QR giriş bilgileri çözümlenemedi|QID Uygulaması|QID oturumunun süresi doldu. Lütfen bu cihazda tekrar giriş yapın.|QR giriş onayı başarısız oldu|Geçerli bir Stripe Checkout bağlantısı alınamadı|Bu cihazda Qmart Pay destekleyen güncel Qmart sürümü yüklü değil. Satın almayı tamamlamak için Qmart uygulamasını yükleyin veya güncelleyin.|Abonelik planı değiştirilemedi|Otomatik yenileme durumu güncellenemedi|Fatura portalı bağlantısı alınamadı|Abonelikleri yönetmek için QID hesabınızla giriş yapın|Sunucu JSON olmayan bir yanıt döndürdü (HTTP {0})',
  'ar-SA':
    'يرجى تسجيل الدخول إلى حساب QID للوصول إلى إعدادات الخادم المشفّرة|فشل طلب QID Cloud Vault (HTTP {0})|لم يتم التعرف على رمز QR صالح لتسجيل الدخول إلى QID|يرجى تسجيل الدخول إلى QID على هذا الجهاز قبل المسح|تعذر تحليل بيانات تسجيل الدخول عبر رمز QR|تطبيق QID|انتهت صلاحية جلسة QID. يرجى تسجيل الدخول مجدداً على هذا الجهاز.|فشل تأكيد تسجيل الدخول عبر رمز QR|لم يتم استلام رابط Stripe Checkout صالح|لا يتوفر إصدار حديث من Qmart يدعم Qmart Pay على هذا الجهاز. يرجى تثبيت Qmart أو تحديثه لإتمام الشراء.|فشل تغيير خطة الاشتراك|فشل تحديث حالة التجديد التلقائي|لم يتم استلام رابط بوابة الفوترة|يرجى تسجيل الدخول إلى حساب QID لإدارة الاشتراكات|أعاد الخادم استجابة غير بصيغة JSON (HTTP {0})',
};

const PARSED: Map<string, Map<string, string>> = new Map<string, Map<string, string>>();
let overrideLocale: string = '';

function ensureParsed(): void {
  if (PARSED.size > 0) {
    return;
  }
  const tags = Object.keys(PACKS);
  for (let i = 0; i < tags.length; i++) {
    const tag = tags[i];
    const parts = PACKS[tag].split('|');
    const dict = new Map<string, string>();
    for (let k = 0; k < KEYS.length; k++) {
      dict.set(KEYS[k], parts[k] ?? KEYS[k]);
    }
    PARSED.set(tag, dict);
  }
}

export function resolveQidLocale(choice?: string): string {
  const rawChoice = (choice ?? overrideLocale ?? '').trim();
  let source = rawChoice;
  if (source.length === 0 || source.toLowerCase() === 'system') {
    try {
      source = String(i18n.System.getSystemLanguage() ?? 'en-US');
    } catch (_) {
      source = 'en-US';
    }
  }
  const normalized = resolveAppLocale(source);
  if (normalized === 'ar') {
    return 'ar-SA';
  }
  if (SUPPORTED_TAGS.includes(normalized)) {
    return normalized;
  }
  const base = normalized.split('-')[0];
  for (let i = 0; i < SUPPORTED_TAGS.length; i++) {
    if (SUPPORTED_TAGS[i].startsWith(base + '-')) {
      return SUPPORTED_TAGS[i];
    }
  }
  return 'en-US';
}

export function setQidSdkLocale(locale: string): void {
  const trimmed = (locale || '').trim();
  overrideLocale = trimmed.toLowerCase() === 'system' ? '' : trimmed;
}

export function qidT(key: string, ...values: string[]): string {
  ensureParsed();
  const tag = resolveQidLocale();
  const dict = PARSED.get(tag) ?? PARSED.get('en-US');
  let out = dict?.get(key) ?? PARSED.get('en-US')?.get(key) ?? key;
  for (let i = 0; i < values.length; i++) {
    out = out.split('{' + i.toString() + '}').join(values[i]);
  }
  return out;
}

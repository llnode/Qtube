// @qseries/qlocalizationkit — Shared 24-Language Built-in Common UI Vocabulary.
// Eliminates duplicated common labels across QDiagnosticsKit, QAccountKit, QUIKit, and apps.

import { formatLocalizedString, resolveAppLocale } from './QLocalePolicy';

export type QCommonStringKey =
  | 'follow_system'
  | 'ok'
  | 'cancel'
  | 'confirm'
  | 'done'
  | 'close'
  | 'back'
  | 'save'
  | 'delete'
  | 'retry'
  | 'copy'
  | 'copied'
  | 'clear'
  | 'search'
  | 'share'
  | 'more'
  | 'settings'
  | 'language'
  | 'loading'
  | 'network_error'
  | 'sign_in'
  | 'sign_out'
  | 'feedback'
  | 'submit';

const COMMON_KEYS: QCommonStringKey[] = [
  'follow_system', 'ok', 'cancel', 'confirm', 'done', 'close', 'back', 'save',
  'delete', 'retry', 'copy', 'copied', 'clear', 'search', 'share', 'more',
  'settings', 'language', 'loading', 'network_error', 'sign_in', 'sign_out', 'feedback', 'submit'
];

const COMMON_PACKS: Record<string, string> = {
  'zh-Hans': '跟随系统|确定|取消|确认|完成|关闭|返回|保存|删除|重试|复制|已复制|清除|搜索|分享|更多|设置|语言|加载中…|网络异常，请稍后重试|登录|退出登录|反馈问题|提交',
  'zh-Hant': '跟隨系統|確定|取消|確認|完成|關閉|返回|儲存|刪除|重試|複製|已複製|清除|搜尋|分享|更多|設定|語言|載入中…|網路異常，請稍後重試|登入|登出|回報問題|提交',
  'en-US': 'Follow System|OK|Cancel|Confirm|Done|Close|Back|Save|Delete|Retry|Copy|Copied|Clear|Search|Share|More|Settings|Language|Loading…|Network error. Please try again.|Sign In|Sign Out|Report an Issue|Submit',
  'en-GB': 'Follow System|OK|Cancel|Confirm|Done|Close|Back|Save|Delete|Retry|Copy|Copied|Clear|Search|Share|More|Settings|Language|Loading…|Network error. Please try again.|Sign In|Sign Out|Report an Issue|Submit',
  'fr-FR': 'Suivre le système|OK|Annuler|Confirmer|Terminé|Fermer|Retour|Enregistrer|Supprimer|Réessayer|Copier|Copié|Effacer|Rechercher|Partager|Plus|Paramètres|Langue|Chargement…|Erreur réseau. Veuillez réessayer.|Se connecter|Se déconnecter|Signaler un problème|Envoyer',
  'de-DE': 'Systemsprache|OK|Abbrechen|Bestätigen|Fertig|Schließen|Zurück|Speichern|Löschen|Erneut versuchen|Kopieren|Kopiert|Leeren|Suchen|Teilen|Mehr|Einstellungen|Sprache|Wird geladen…|Netzwerkfehler. Bitte erneut versuchen.|Anmelden|Abmelden|Problem melden|Senden',
  'ja-JP': 'システムに従う|OK|キャンセル|確認|完了|閉じる|戻る|保存|削除|再試行|コピー|コピー済み|クリア|検索|共有|その他|設定|言語|読み込み中…|ネットワークエラーが発生しました|ログイン|ログアウト|問題を報告|送信',
  'ko-KR': '시스템 설정 따르기|확인|취소|확인|완료|닫기|뒤로|저장|삭제|다시 시도|복사|복사됨|지우기|검색|공유|더보기|설정|언어|불러오는 중…|네트워크 오류가 발생했습니다|로그인|로그아웃|문제 신고|제출',
  'it-IT': 'Segui sistema|OK|Annulla|Conferma|Fatto|Chiudi|Indietro|Salva|Elimina|Riprova|Copia|Copiato|Cancella|Cerca|Condividi|Altro|Impostazioni|Lingua|Caricamento…|Errore di rete. Riprova.|Accedi|Esci|Segnala un problema|Invia',
  'nl-NL': 'Systeem volgen|OK|Annuleren|Bevestigen|Klaar|Sluiten|Terug|Opslaan|Verwijderen|Opnieuw proberen|Kopiëren|Gekopieerd|Wissen|Zoeken|Delen|Meer|Instellingen|Taal|Laden…|Netwerkfout. Probeer opnieuw.|Inloggen|Uitloggen|Probleem melden|Verzenden',
  'es-ES': 'Seguir al sistema|Aceptar|Cancelar|Confirmar|Listo|Cerrar|Atrás|Guardar|Eliminar|Reintentar|Copiar|Copiado|Borrar|Buscar|Compartir|Más|Ajustes|Idioma|Cargando…|Error de red. Inténtalo de nuevo.|Iniciar sesión|Cerrar sesión|Informar de un problema|Enviar',
  'es-419': 'Seguir al sistema|Aceptar|Cancelar|Confirmar|Listo|Cerrar|Atrás|Guardar|Eliminar|Reintentar|Copiar|Copiado|Borrar|Buscar|Compartir|Más|Configuración|Idioma|Cargando…|Error de red. Intenta de nuevo.|Iniciar sesión|Cerrar sesión|Reportar un problema|Enviar',
  'pt-PT': 'Seguir o sistema|OK|Cancelar|Confirmar|Concluir|Fechar|Voltar|Guardar|Eliminar|Tentar novamente|Copiar|Copiado|Limpar|Pesquisar|Partilhar|Mais|Definições|Idioma|A carregar…|Erro de rede. Tente novamente.|Iniciar sessão|Terminar sessão|Comunicar problema|Enviar',
  'pt-BR': 'Seguir o sistema|OK|Cancelar|Confirmar|Concluir|Fechar|Voltar|Salvar|Excluir|Tentar novamente|Copiar|Copiado|Limpar|Pesquisar|Compartilhar|Mais|Configurações|Idioma|Carregando…|Erro de rede. Tente novamente.|Entrar|Sair|Relatar um problema|Enviar',
  'ar': 'اتباع النظام|حسناً|إلغاء|تأكيد|تم|إغلاق|رجوع|حفظ|حذف|إعادة المحاولة|نسخ|تم النسخ|مسح|بحث|مشاركة|المزيد|الإعدادات|اللغة|جاري التحميل…|خطأ في الشبكة. حاول مجدداً.|تسجيل الدخول|تسجيل الخروج|الإبلاغ عن مشكلة|إرسال',
  'id-ID': 'Ikuti Sistem|OK|Batal|Konfirmasi|Selesai|Tutup|Kembali|Simpan|Hapus|Coba Lagi|Salin|Disalin|Bersihkan|Cari|Bagikan|Lainnya|Pengaturan|Bahasa|Memuat…|Kesalahan jaringan. Coba lagi.|Masuk|Keluar|Laporkan Masalah|Kirim',
  'vi-VN': 'Theo hệ thống|OK|Hủy|Xác nhận|Xong|Đóng|Quay lại|Lưu|Xóa|Thử lại|Sao chép|Đã sao chép|Xóa sạch|Tìm kiếm|Chia sẻ|Thêm|Cài đặt|Ngôn ngữ|Đang tải…|Lỗi mạng. Vui lòng thử lại.|Đăng nhập|Đăng xuất|Báo cáo sự cố|Gửi',
  'th-TH': 'ตามระบบ|ตกลง|ยกเลิก|ยืนยัน|เสร็จสิ้น|ปิด|กลับ|บันทึก|ลบ|ลองอีกครั้ง|คัดลอก|คัดลอกแล้ว|ล้าง|ค้นหา|แชร์|เพิ่มเติม|การตั้งค่า|ภาษา|กำลังโหลด…|เครือข่ายขัดข้อง โปรดลองอีกครั้ง|เข้าสู่ระบบ|ออกจากระบบ|แจ้งปัญหา|ส่ง',
  'ms-MY': 'Ikut Sistem|OK|Batal|Sahkan|Selesai|Tutup|Kembali|Simpan|Padam|Cuba Lagi|Salin|Disalin|Kosongkan|Cari|Kongsi|Lagi|Tetapan|Bahasa|Memuatkan…|Ralat rangkaian. Sila cuba lagi.|Log Masuk|Log Keluar|Laporkan Masalah|Hantar',
  'fil-PH': 'Sundin ang System|OK|Kanselahin|Kumpirmahin|Tapos|Isara|Bumalik|I-save|Tanggalin|Subukan Muli|Kopyahin|Nakopya|Linisin|Maghanap|Ibahagi|Higit pa|Mga Setting|Wika|Naglo-load…|Error sa network. Subukan muli.|Mag-sign In|Mag-sign Out|Mag-ulat ng Isyu|Ipadala',
  'sw': 'Fuata Mfumo|Sawa|Ghairi|Thibitisha|Maliza|Funga|Rudi|Hifadhi|Futa|Jaribu Tena|Nakili|Imenakiliwa|Safisha|Tafuta|Shiriki|Zaidi|Mipangilio|Lugha|Inapakia…|Hitilafu ya mtandao. Jaribu tena.|Ingia|Toka|Ripoti Tatizo|Tuma',
  'tr-TR': 'Sistemi İzle|Tamam|İptal|Onayla|Bitti|Kapat|Geri|Kaydet|Sil|Tekrar Dene|Kopyala|Kopyalandı|Temizle|Ara|Paylaş|Daha Fazla|Ayarlar|Dil|Yükleniyor…|Ağ hatası. Lütfen tekrar deneyin.|Giriş Yap|Çıkış Yap|Sorun Bildir|Gönder',
  'ru-RU': 'Как в системе|ОК|Отмена|Подтвердить|Готово|Закрыть|Назад|Сохранить|Удалить|Повторить|Копировать|Скопировано|Очистить|Поиск|Поделиться|Ещё|Настройки|Язык|Загрузка…|Ошибка сети. Повторите попытку.|Войти|Выйти|Сообщить о проблеме|Отправить',
  'pl-PL': 'Zgodnie z systemem|OK|Anuluj|Potwierdź|Gotowe|Zamknij|Wstecz|Zapisz|Usuń|Spróbuj ponownie|Kopiuj|Skopiowano|Wyczyść|Szukaj|Udostępnij|Więcej|Ustawienia|Język|Ładowanie…|Błąd sieci. Spróbuj ponownie.|Zaloguj się|Wyloguj się|Zgłoś problem|Wyślij'
};

const PARSED_COMMON: Map<string, Map<string, string>> = new Map();

function ensureCommonParsed(): void {
  if (PARSED_COMMON.size > 0) {
    return;
  }
  const tags = Object.keys(COMMON_PACKS);
  for (let i = 0; i < tags.length; i++) {
    const tag = tags[i];
    const parts = COMMON_PACKS[tag].split('|');
    const dict = new Map<string, string>();
    for (let k = 0; k < COMMON_KEYS.length; k++) {
      dict.set(COMMON_KEYS[k], parts[k] ?? COMMON_KEYS[k]);
    }
    PARSED_COMMON.set(tag, dict);
  }
}

export function commonT(
  locale: string,
  key: QCommonStringKey,
  p0?: string | number,
  p1?: string | number
): string {
  ensureCommonParsed();
  const resolved = resolveAppLocale(locale);
  const dict = PARSED_COMMON.get(resolved) ?? PARSED_COMMON.get('en-US');
  const raw = dict?.get(key) ?? PARSED_COMMON.get('en-US')?.get(key) ?? key;
  return formatLocalizedString(raw, p0, p1);
}

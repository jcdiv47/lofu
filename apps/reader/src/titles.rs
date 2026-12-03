//! The system header's look where nsh has no prop for it (iOS):
//!
//! - **Large titles in the app's serif.** nsh gives each page's bar an
//!   appearance whose title attributes hold only the color. Every large title
//!   attributes dictionary set on a `UINavigationBarAppearance` gets
//!   Source Serif 4 Bold at 34 points, tracked in a little (the design's
//!   large titles), unless it names a font already. The font is the app's
//!   own (`assets/fonts`), registered by nsh before the first frame; until it
//!   is, the system's font stays.
//! - **Bar buttons in the stamp.** The bar's own tint doesn't reach the
//!   glass buttons of iOS 26: each button put in a bar (Settings, •••) gets
//!   the stamp's color, which follows the appearance. The back button keeps
//!   the ink, as in the design.
//! - **Back buttons without a title.** The design's back button is the
//!   chevron alone ("‹", never "‹ Library"): each navigation item's back
//!   button shows minimally.
//!
//! The setters are replaced once, at start (`install`), with ones that
//! adjust what they're given and call the originals.

use std::sync::OnceLock;

use block2::RcBlock;
use objc2::rc::{Allocated, Retained};
use objc2::runtime::{AnyClass, AnyObject, Imp, Sel};
use objc2::{class, msg_send, sel};
use objc2_foundation::NSString;

/// The large titles' face (`SourceSerif4-Bold.ttf`'s PostScript name) and size.
const SERIF: &str = "SourceSerif4-Bold";
const SIZE: f64 = 34.0;
/// -0.01em, as the design tracks its large titles.
const KERN: f64 = -0.34;

/// The stamp, light and dark (`nsh.json`'s theme).
const STAMP_LIGHT: [f64; 3] = [0xc2 as f64, 0x41 as f64, 0x2d as f64];
const STAMP_DARK: [f64; 3] = [0xf0 as f64, 0x69 as f64, 0x4f as f64];

static LARGE_TITLE: OnceLock<usize> = OnceLock::new();
static RIGHT_ITEMS: OnceLock<usize> = OnceLock::new();
static LEFT_ITEMS: OnceLock<usize> = OnceLock::new();
static BACK_TITLE: OnceLock<usize> = OnceLock::new();
static RIGHT: OnceLock<usize> = OnceLock::new();
static LEFT: OnceLock<usize> = OnceLock::new();

type SetObject = unsafe extern "C-unwind" fn(*mut AnyObject, Sel, *mut AnyObject);
type SetItems = unsafe extern "C-unwind" fn(*mut AnyObject, Sel, *mut AnyObject, bool);

/// Replaces `sel`'s implementation on `cls` with `imp`, keeping the original in `slot`.
unsafe fn swap(cls: &AnyClass, sel: Sel, imp: Imp, slot: &OnceLock<usize>) {
    if slot.get().is_some() {
        return;
    }
    let Some(method) = cls.instance_method(sel) else {
        return;
    };
    // SAFETY: `imp` has the method's signature (the callers pair them).
    let original = unsafe { method.set_implementation(imp) };
    let _ = slot.set(original as usize);
}

fn original<T: Copy>(slot: &OnceLock<usize>) -> Option<T> {
    // SAFETY: the slot holds the function pointer `swap` replaced, of type T.
    slot.get().map(|&p| unsafe { std::mem::transmute_copy::<usize, T>(&p) })
}

unsafe extern "C-unwind" fn set_large_title(this: *mut AnyObject, cmd: Sel, attrs: *mut AnyObject) {
    let Some(call) = original::<SetObject>(&LARGE_TITLE) else {
        return;
    };
    unsafe {
        let font_key = NSString::from_str("NSFont");
        let kern_key = NSString::from_str("NSKern");
        let has_font = !attrs.is_null() && {
            let font: *mut AnyObject = msg_send![attrs, objectForKey: &*font_key];
            !font.is_null()
        };
        let font: *mut AnyObject =
            msg_send![class!(UIFont), fontWithName: &*NSString::from_str(SERIF), size: SIZE];
        if has_font || font.is_null() {
            return call(this, cmd, attrs);
        }
        let dict: Retained<AnyObject> = if attrs.is_null() {
            msg_send![class!(NSMutableDictionary), new]
        } else {
            msg_send![attrs, mutableCopy]
        };
        let _: () = msg_send![&*dict, setObject: font, forKey: &*font_key];
        let kern: Retained<AnyObject> = msg_send![class!(NSNumber), numberWithDouble: KERN];
        let _: () = msg_send![&*dict, setObject: &*kern, forKey: &*kern_key];
        call(this, cmd, Retained::as_ptr(&dict) as *mut AnyObject);
    }
}

/// The stamp as a color that follows the appearance.
pub fn stamp() -> Retained<AnyObject> {
    let rgb = |c: [f64; 3]| -> Retained<AnyObject> {
        unsafe {
            msg_send![
                class!(UIColor),
                colorWithRed: c[0] / 255.0,
                green: c[1] / 255.0,
                blue: c[2] / 255.0,
                alpha: 1.0f64
            ]
        }
    };
    let light = rgb(STAMP_LIGHT);
    let dark = rgb(STAMP_DARK);
    let provider = RcBlock::new(move |traits: *mut AnyObject| -> *mut AnyObject {
        // UIUserInterfaceStyleDark is 2.
        let style: isize = unsafe { msg_send![traits, userInterfaceStyle] };
        Retained::as_ptr(if style == 2 { &dark } else { &light }) as *mut AnyObject
    });
    unsafe {
        let made: Allocated<AnyObject> = msg_send![class!(UIColor), alloc];
        msg_send![made, initWithDynamicProvider: &*provider]
    }
}

thread_local! {
    static STAMP: Retained<AnyObject> = stamp();
}

/// Tints each of the bar buttons in `items` (an NSArray) in the stamp.
unsafe fn tint(items: *mut AnyObject) {
    if items.is_null() {
        return;
    }
    unsafe {
        let n: usize = msg_send![items, count];
        for i in 0..n {
            let item: *mut AnyObject = msg_send![items, objectAtIndex: i];
            STAMP.with(|c| {
                let _: () = msg_send![item, setTintColor: &**c];
            });
        }
    }
}

unsafe extern "C-unwind" fn set_right_items(
    this: *mut AnyObject,
    cmd: Sel,
    items: *mut AnyObject,
    animated: bool,
) {
    unsafe { tint(items) };
    if let Some(call) = original::<SetItems>(&RIGHT_ITEMS) {
        unsafe { call(this, cmd, items, animated) }
    }
}

unsafe extern "C-unwind" fn set_left_items(
    this: *mut AnyObject,
    cmd: Sel,
    items: *mut AnyObject,
    animated: bool,
) {
    unsafe { tint(items) };
    if let Some(call) = original::<SetItems>(&LEFT_ITEMS) {
        unsafe { call(this, cmd, items, animated) }
    }
}

unsafe extern "C-unwind" fn set_right(this: *mut AnyObject, cmd: Sel, items: *mut AnyObject) {
    unsafe { tint(items) };
    if let Some(call) = original::<SetObject>(&RIGHT) {
        unsafe { call(this, cmd, items) }
    }
}

unsafe extern "C-unwind" fn set_left(this: *mut AnyObject, cmd: Sel, items: *mut AnyObject) {
    unsafe { tint(items) };
    if let Some(call) = original::<SetObject>(&LEFT) {
        unsafe { call(this, cmd, items) }
    }
}

unsafe extern "C-unwind" fn set_back_title(this: *mut AnyObject, cmd: Sel, title: *mut AnyObject) {
    if let Some(call) = original::<SetObject>(&BACK_TITLE) {
        unsafe { call(this, cmd, title) }
    }
    // UINavigationItemBackButtonDisplayModeMinimal: the chevron alone.
    let _: () = unsafe { msg_send![this, setBackButtonDisplayMode: 2isize] };
}

/// Puts the replacements in place (once; on the main thread, before the first page).
pub fn install() {
    unsafe {
        if let Some(cls) = AnyClass::get(c"UINavigationBarAppearance") {
            swap(
                cls,
                sel!(setLargeTitleTextAttributes:),
                std::mem::transmute::<SetObject, Imp>(set_large_title),
                &LARGE_TITLE,
            );
        }
        if let Some(cls) = AnyClass::get(c"UINavigationItem") {
            swap(
                cls,
                sel!(setRightBarButtonItems:animated:),
                std::mem::transmute::<SetItems, Imp>(set_right_items),
                &RIGHT_ITEMS,
            );
            swap(
                cls,
                sel!(setLeftBarButtonItems:animated:),
                std::mem::transmute::<SetItems, Imp>(set_left_items),
                &LEFT_ITEMS,
            );
            swap(
                cls,
                sel!(setRightBarButtonItems:),
                std::mem::transmute::<SetObject, Imp>(set_right),
                &RIGHT,
            );
            swap(
                cls,
                sel!(setLeftBarButtonItems:),
                std::mem::transmute::<SetObject, Imp>(set_left),
                &LEFT,
            );
            swap(
                cls,
                sel!(setBackButtonTitle:),
                std::mem::transmute::<SetObject, Imp>(set_back_title),
                &BACK_TITLE,
            );
        }
    }
}

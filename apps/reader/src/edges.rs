//! `lofu.scrollEdge` (iOS 26): the system's own scroll edge effect, where
//! the app had to imitate it with a backdrop blur (`TopEdge`, `BottomEdge`).
//!
//! UIKit draws the effect (the page blurring and fading out under the bars'
//! glass) on a page's scroll view once it knows which one it is. It finds it
//! when a screen's view *is* the scroll view, and nsh's never is: the
//! scroll view of a `List` or a `RichEditor` sits deep under the screen.
//! This component, an empty view placed in the page, tells UIKit:
//!
//! - `edge: "top"`: the screen's controller is given the scroll view
//!   (`setContentScrollView:forEdge:`), and the navigation bar is made a
//!   container of elements over its top edge, so the bar's glass gets the
//!   effect beneath it, as in any UIKit app. (nsh insets its pages itself,
//!   and the bar doesn't take the effect from the controller alone.)
//! - `edge: "bottom"`: the view holding the component (the row of controls
//!   floating at the page's foot) gets a `UIScrollEdgeElementContainerInteraction`
//!   for the scroll view's bottom edge, so the effect is shaped around its
//!   glass, the search field and the buttons.
//!
//! A page that pads its content under the bar itself (the reader: nsh
//! gives a `RichEditor`'s scroll view no inset adjustment) sets `inset`.
//! UIKit draws the effect only as deep as the scroll view's inset at that
//! edge, which is then none: the text scrolled sharp under the bar's
//! buttons. With `inset`, the scroll view is given the safe area's inset at
//! that edge itself, and the page leaves that room out of its padding.
//! `hard` gives the edge UIKit's hard style, for a bar whose title is a
//! view of the page's own, which the soft style leaves text sharp under.
//! `soft` gives it the soft style where UIKit would pick the hard one (under
//! a large title): the page fades out under the bar, with no line where it ends.
//! `subtitle` (with `edge: "top"`) is the bar's subtitle, under the large
//! title and under the title folded into the bar (`navigationItem.subtitle`,
//! iOS 26), which nsh's pages have no prop for.
//!
//! The page's scroll view is the first one big enough to be the page (half
//! the screen's height) under the screen's view, breadth first. Pages mount
//! their views in any order, so it looks again on every layout until it
//! finds one, and drops what it set up when it leaves the window.

use std::cell::RefCell;
use std::rc::Rc;
use std::time::{Duration, Instant};

use nsh_core::JsonValue;
use nsh_platform_ios::{ComponentContext, Components, NativeComponent};
use objc2::rc::{Retained, Weak};
use objc2::runtime::{AnyClass, AnyObject};
use objc2::{DefinedClass, MainThreadMarker, MainThreadOnly, class, define_class, msg_send};
use objc2_foundation::{NSPoint, NSRect, NSString};
use objc2_ui_kit::UIView;

#[derive(Clone, Copy, PartialEq, Eq)]
enum Edge {
    Top,
    Bottom,
}

#[derive(Default)]
struct State {
    edge: Option<Edge>,
    /// The scroll view is given the safe area's inset at `edge` (`inset`).
    inset: bool,
    /// The effect at `edge` is UIKit's hard one (`hard`).
    hard: bool,
    /// The effect at `edge` is UIKit's soft one (`soft`).
    soft: bool,
    /// The bar's subtitle (`subtitle`, `edge: "top"`), and whether it's set
    /// on the page's navigation item as it is now.
    subtitle: Option<String>,
    subtitle_shown: bool,
    /// When the subtitle came or went (`keep_open`).
    keep_open: Option<Instant>,
    /// The scroll view it was attached to.
    scroll: Option<Weak<AnyObject>>,
    /// The interaction and the view it was added to: the navigation bar
    /// (`top`) or the row of controls (`bottom`).
    interaction: Option<(Retained<AnyObject>, Weak<AnyObject>)>,
    /// `top`: the controller given the scroll view.
    controller: Option<Weak<AnyObject>>,
    /// `top`: the inset adjustment the scroll view takes from the one it
    /// replaced. nsh sets a later scroll view's back to `never` as it lays
    /// it out, so it is set again on every layout until it holds.
    behavior: Option<isize>,
}

define_class!(
    /// The component's view: empty, lets touches through, and attaches its
    /// page's scroll view when it moves into a window and as it's laid out.
    #[unsafe(super(UIView))]
    #[thread_kind = MainThreadOnly]
    #[name = "LofuScrollEdgeView"]
    #[ivars = RefCell<State>]
    struct EdgeView;

    impl EdgeView {
        #[unsafe(method(didMoveToWindow))]
        fn did_move_to_window(&self) {
            // SAFETY: UIView's own method, on the main thread.
            let _: () = unsafe { msg_send![super(self), didMoveToWindow] };
            let window: Option<Retained<AnyObject>> = unsafe { msg_send![self, window] };
            if window.is_some() {
                self.attach();
            } else {
                self.detach();
            }
        }

        #[unsafe(method(layoutSubviews))]
        fn layout_subviews(&self) {
            // SAFETY: UIView's own method, on the main thread.
            let _: () = unsafe { msg_send![super(self), layoutSubviews] };
            self.attach();
        }
    }
);

impl EdgeView {
    fn new(mtm: MainThreadMarker) -> Retained<Self> {
        let this = Self::alloc(mtm).set_ivars(RefCell::new(State::default()));
        // SAFETY: UIView's designated initializer, then plain setters.
        unsafe {
            let this: Retained<Self> = msg_send![super(this), initWithFrame: NSRect::ZERO];
            let _: () = msg_send![&*this, setUserInteractionEnabled: false];
            let _: () = msg_send![&*this, setAccessibilityElementsHidden: true];
            this
        }
    }

    /// The edge effect's APIs, which iOS 26 brought.
    fn supported() -> bool {
        AnyClass::get(c"UIScrollEdgeElementContainerInteraction").is_some()
    }

    fn set_inset(&self, inset: bool) {
        if self.ivars().borrow().inset == inset {
            return;
        }
        self.ivars().borrow_mut().inset = inset;
        self.attach();
    }

    fn set_hard(&self, hard: bool) {
        if self.ivars().borrow().hard == hard {
            return;
        }
        self.ivars().borrow_mut().hard = hard;
        self.attach();
    }

    fn set_subtitle(&self, subtitle: Option<String>) {
        let mut state = self.ivars().borrow_mut();
        if state.subtitle == subtitle {
            return;
        }
        state.subtitle = subtitle;
        state.subtitle_shown = false;
        drop(state);
        self.show_subtitle();
    }

    /// Puts `subtitle` on the page's navigation item, once it's in a window
    /// (its controller is found through the responder chain).
    fn show_subtitle(&self) {
        let (edge, shown) = {
            let state = self.ivars().borrow();
            (state.edge, state.subtitle_shown)
        };
        if edge != Some(Edge::Top) || shown || !Self::supported() {
            return;
        }
        // SAFETY: UIKit's own classes and methods, on the main thread.
        unsafe {
            let window: Option<Retained<AnyObject>> = msg_send![self, window];
            if window.is_none() {
                return;
            }
            let Some(controller) = controller_of(self) else {
                return;
            };
            let item: Retained<AnyObject> = msg_send![&*controller, navigationItem];
            let had: Option<Retained<AnyObject>> = msg_send![&*item, subtitle];
            let text = self.ivars().borrow().subtitle.clone();
            let text = text.map(|t| NSString::from_str(&t));
            // A subtitle come or gone makes the large title taller or
            // shorter: a page resting at its top is kept there (`keep_open`).
            if had.is_some() != text.is_some() {
                self.ivars().borrow_mut().keep_open = Some(Instant::now());
            }
            let _: () = msg_send![&*item, setSubtitle: text.as_deref()];
        }
        self.ivars().borrow_mut().subtitle_shown = true;
    }

    /// For a moment after the large title grew a subtitle (or lost it): a
    /// page left resting part way into its title, which nothing touches,
    /// has the title open again. The subtitle comes with the page, often
    /// on the scroll view a later layout puts in (the list measured), which
    /// takes the open title's height from before the subtitle (`adopt_behavior`).
    fn keep_open(&self) {
        let Some(since) = self.ivars().borrow().keep_open else {
            return;
        };
        if since.elapsed() > Duration::from_millis(1200) {
            self.ivars().borrow_mut().keep_open = None;
            return;
        }
        // SAFETY: UIKit's own classes and methods, on the main thread.
        unsafe {
            let Some(controller) = controller_of(self) else {
                return;
            };
            let Some(root) = msg_send![&*controller, viewIfLoaded] else {
                return;
            };
            let root: Retained<AnyObject> = root;
            let Some(scroll) = page_scroll_view(&root) else {
                return;
            };
            let tracking: bool = msg_send![&*scroll, isTracking];
            let decelerating: bool = msg_send![&*scroll, isDecelerating];
            if tracking || decelerating {
                self.ivars().borrow_mut().keep_open = None;
                return;
            }
            let nav: Option<Retained<AnyObject>> = msg_send![&*controller, navigationController];
            let Some(nav) = nav else {
                return;
            };
            let bar: Retained<AnyObject> = msg_send![&*nav, navigationBar];
            let inset: Insets = msg_send![&*scroll, adjustedContentInset];
            let offset: NSPoint = msg_send![&*scroll, contentOffset];
            // Not inset yet, or scrolled into the page: nothing to do.
            if inset.top <= 0.0 || offset.y > -inset.top + 0.5 {
                return;
            }
            // The bar folded while the page rests at its top (a large title's
            // bar folded is the compact one's height, 44 to 54 points): pulled
            // past the top, UIKit opens the title out, as under a finger, and
            // the page then rests at the top of the inset that gives it.
            let frame: NSRect = msg_send![&*bar, frame];
            if frame.size.height < 64.0 {
                let pulled = NSPoint {
                    x: offset.x,
                    y: -inset.top - 120.0,
                };
                let _: () = msg_send![&*scroll, setContentOffset: pulled];
                let _: () = msg_send![&*bar, layoutIfNeeded];
                let _: () = msg_send![&*root, layoutIfNeeded];
                let open: Insets = msg_send![&*scroll, adjustedContentInset];
                let top = NSPoint {
                    x: offset.x,
                    y: -open.top,
                };
                let _: () = msg_send![&*scroll, setContentOffset: top];
            }
        }
    }

    fn set_soft(&self, soft: bool) {
        if self.ivars().borrow().soft == soft {
            return;
        }
        self.ivars().borrow_mut().soft = soft;
        self.attach();
    }

    fn set_edge(&self, edge: Option<Edge>) {
        if self.ivars().borrow().edge == edge {
            return;
        }
        self.detach();
        self.ivars().borrow_mut().edge = edge;
        self.attach();
    }

    /// Finds the page's scroll view and hands it to UIKit: once, and again
    /// when the page's scroll view is another (the library's layout changed).
    fn attach(&self) {
        self.show_subtitle();
        self.attach_scroll();
        self.keep_open();
    }

    fn attach_scroll(&self) {
        let Some(edge) = self.ivars().borrow().edge else {
            return;
        };
        if !Self::supported() {
            return;
        }
        // SAFETY: UIKit's own classes and methods, on the main thread.
        unsafe {
            let window: Option<Retained<AnyObject>> = msg_send![self, window];
            if window.is_none() {
                return;
            }
            let Some(controller) = controller_of(self) else {
                return;
            };
            let Some(root) = msg_send![&*controller, viewIfLoaded] else {
                return;
            };
            let root: Retained<AnyObject> = root;
            let Some(scroll) = page_scroll_view(&root) else {
                return;
            };
            if edge == Edge::Top {
                tallest_top(&controller, &root, &scroll);
            }
            if self.ivars().borrow().inset {
                inset_at(&scroll, edge);
            }
            if self.ivars().borrow().hard {
                style_edge(&scroll, edge, true);
            } else if self.ivars().borrow().soft {
                style_edge(&scroll, edge, false);
            }
            let current = self.ivars().borrow().scroll.as_ref().and_then(|s| s.load());
            if current.is_some_and(|c| Retained::as_ptr(&c) == Retained::as_ptr(&scroll)) {
                let want = self.ivars().borrow().behavior;
                if let Some(want) = want {
                    adopt_behavior(&controller, &root, &scroll, want);
                }
                return;
            }
            self.detach();
            let mut state = self.ivars().borrow_mut();
            match edge {
                Edge::Top => {
                    // A scroll view made after the page's first (the library's
                    // layout changed) comes with no inset adjustment: nsh gives
                    // UIKit's automatic one only to those the page mounts with,
                    // and the bar's height to the content with it, and sets a
                    // later one's back to `never` as it lays it out. It takes
                    // what the page's first had (the one it replaces is often
                    // gone by now, and the controller's weak hold on it with
                    // it), again on every layout until it holds.
                    let ours: isize = msg_send![&*scroll, contentInsetAdjustmentBehavior];
                    if let Some(first) = first_behavior(&controller, ours) {
                        adopt_behavior(&controller, &root, &scroll, first);
                        state.behavior = Some(first);
                    }
                    // NSDirectionalRectEdgeTop
                    let _: () = msg_send![&*controller, setContentScrollView: &*scroll, forEdge: 1usize];
                    state.controller = Some(Weak::from_retained(&controller));
                    // nsh insets the page itself, so the bar doesn't take the
                    // effect from the controller alone: the bar is also made
                    // a container of elements over the scroll view's top edge.
                    let nav: Option<Retained<AnyObject>> = msg_send![&*controller, navigationController];
                    if let Some(nav) = nav {
                        let bar: Retained<AnyObject> = msg_send![&*nav, navigationBar];
                        let interaction = edge_interaction(&scroll, 1);
                        let _: () = msg_send![&*bar, addInteraction: &*interaction];
                        state.interaction = Some((interaction, Weak::from_retained(&bar)));
                    }
                }
                Edge::Bottom => {
                    // The row of controls: the component's host container's parent.
                    let host: Option<Retained<AnyObject>> = msg_send![self, superview];
                    let Some(row) = host.and_then(|h| {
                        let row: Option<Retained<AnyObject>> = msg_send![&*h, superview];
                        row
                    }) else {
                        return;
                    };
                    // UIRectEdgeBottom
                    let interaction = edge_interaction(&scroll, 4);
                    let _: () = msg_send![&*row, addInteraction: &*interaction];
                    state.interaction = Some((interaction, Weak::from_retained(&row)));
                }
            }
            state.scroll = Some(Weak::from_retained(&scroll));
        }
    }

    /// Undoes `attach`: the page is leaving, or the edge changed.
    fn detach(&self) {
        let mut state = self.ivars().borrow_mut();
        state.scroll = None;
        // SAFETY: UIKit's own methods, on the main thread.
        unsafe {
            if let Some((interaction, row)) = state.interaction.take()
                && let Some(row) = row.load()
            {
                let _: () = msg_send![&*row, removeInteraction: &*interaction];
            }
            // The controller keeps the scroll view: it's the page's own, and
            // a component made again for the same page may have set it already.
            state.controller = None;
            state.behavior = None;
        }
    }
}

thread_local! {
    /// The inset adjustment the first scroll view each page mounted with had
    /// (nsh's automatic one), by controller.
    static FIRST: RefCell<Vec<(Weak<AnyObject>, isize)>> = const { RefCell::new(Vec::new()) };
    /// The tallest top safe area each page's scroll view has had (its bar
    /// with the large title open), by controller and by the width of its
    /// view: turned on its side, a phone's bar has no large title.
    static TALLEST: RefCell<Vec<(Weak<AnyObject>, u32, f64)>> = const { RefCell::new(Vec::new()) };
}

/// The inset adjustment `controller`'s first scroll view had, once a later
/// one is attached; `None` for the first (whose `behavior` it keeps).
fn first_behavior(controller: &Retained<AnyObject>, behavior: isize) -> Option<isize> {
    FIRST.with_borrow_mut(|seen| {
        seen.retain(|(c, _)| c.load().is_some());
        let at = seen.iter().position(|(c, _)| {
            c.load().is_some_and(|c| Retained::as_ptr(&c) == Retained::as_ptr(controller))
        });
        match at {
            Some(i) => Some(seen[i].1),
            None => {
                seen.push((Weak::from_retained(controller), behavior));
                None
            }
        }
    })
}

/// The top of `scroll`'s safe area with its page's large title open (at
/// this width): the tallest it has been (it's shorter while the title is folded).
unsafe fn tallest_top(controller: &Retained<AnyObject>, root: &AnyObject, scroll: &AnyObject) -> f64 {
    let now: Insets = unsafe { msg_send![scroll, safeAreaInsets] };
    let bounds: NSRect = unsafe { msg_send![root, bounds] };
    let width = bounds.size.width.round() as u32;
    TALLEST.with_borrow_mut(|seen| {
        seen.retain(|(c, _, _)| c.load().is_some());
        let at = seen.iter().position(|(c, w, _)| {
            *w == width
                && c.load().is_some_and(|c| Retained::as_ptr(&c) == Retained::as_ptr(controller))
        });
        match at {
            Some(i) => {
                seen[i].2 = seen[i].2.max(now.top);
                seen[i].2
            }
            None => {
                seen.push((Weak::from_retained(controller), width, now.top));
                now.top
            }
        }
    })
}

/// Gives `scroll` the inset adjustment `behavior` (when it hasn't it), its
/// content starting at the top of the inset it now has (under the large
/// title), not under the bar. With the large title shown, as a page opens,
/// even if the list it replaces had been scrolled under the bar: UIKit
/// opens the title out as it follows.
unsafe fn adopt_behavior(
    controller: &Retained<AnyObject>,
    root: &AnyObject,
    scroll: &AnyObject,
    behavior: isize,
) {
    unsafe {
        let ours: isize = msg_send![scroll, contentInsetAdjustmentBehavior];
        if ours == behavior {
            return;
        }
        let _: () = msg_send![scroll, setContentInsetAdjustmentBehavior: behavior];
        let offset: NSPoint = msg_send![scroll, contentOffset];
        if offset.y == 0.0 {
            let inset: Insets = msg_send![scroll, contentInset];
            let top = NSPoint {
                x: offset.x,
                y: -(tallest_top(controller, root, scroll) + inset.top),
            };
            let _: () = msg_send![scroll, setContentOffset: top];
        }
    }
}

/// `UIEdgeInsets`.
#[repr(C)]
#[derive(Clone, Copy)]
struct Insets {
    top: f64,
    left: f64,
    bottom: f64,
    right: f64,
}

// SAFETY: the layout of UIKit's `UIEdgeInsets` (four `CGFloat`s).
unsafe impl objc2::Encode for Insets {
    const ENCODING: objc2::Encoding = objc2::Encoding::Struct(
        "UIEdgeInsets",
        &[f64::ENCODING, f64::ENCODING, f64::ENCODING, f64::ENCODING],
    );
}

/// Gives `scroll` the safe area's inset at `edge` as its content inset there
/// (again on every layout: the bar is lower with the status bar shown). At
/// the top, a page scrolled to its start stays there, under the bar.
unsafe fn inset_at(scroll: &AnyObject, edge: Edge) {
    unsafe {
        let safe: Insets = msg_send![scroll, safeAreaInsets];
        let mut inset: Insets = msg_send![scroll, contentInset];
        let (now, want) = match edge {
            Edge::Top => (inset.top, safe.top),
            Edge::Bottom => (inset.bottom, safe.bottom),
        };
        if now == want {
            return;
        }
        let offset: NSPoint = msg_send![scroll, contentOffset];
        match edge {
            Edge::Top => inset.top = want,
            Edge::Bottom => inset.bottom = want,
        }
        let _: () = msg_send![scroll, setContentInset: inset];
        if edge == Edge::Top && offset.y <= -now {
            let top = NSPoint { x: offset.x, y: -want };
            let _: () = msg_send![scroll, setContentOffset: top];
        }
    }
}

/// Gives `scroll`'s effect at `edge` UIKit's hard style (`hard`): the page
/// blurs out under the whole bar behind a dividing line, as UIKit has it
/// under a large title, rather than mostly around the bar's glass items (the
/// soft style, which leaves text sharp under a title of the page's own).
/// Otherwise the soft style, fading out with no line.
unsafe fn style_edge(scroll: &AnyObject, edge: Edge, hard: bool) {
    unsafe {
        let effect: Retained<AnyObject> = match edge {
            Edge::Top => msg_send![scroll, topEdgeEffect],
            Edge::Bottom => msg_send![scroll, bottomEdgeEffect],
        };
        let style: Retained<AnyObject> = if hard {
            msg_send![class!(UIScrollEdgeEffectStyle), hardStyle]
        } else {
            msg_send![class!(UIScrollEdgeEffectStyle), softStyle]
        };
        let _: () = msg_send![&*effect, setStyle: &*style];
    }
}

/// An interaction marking its view as holding elements over `scroll`'s `edge` (a `UIRectEdge`).
unsafe fn edge_interaction(scroll: &AnyObject, edge: usize) -> Retained<AnyObject> {
    unsafe {
        let interaction: Retained<AnyObject> =
            msg_send![class!(UIScrollEdgeElementContainerInteraction), new];
        let _: () = msg_send![&*interaction, setScrollView: scroll];
        let _: () = msg_send![&*interaction, setEdge: edge];
        interaction
    }
}

/// The view controller whose view holds `view`: the first in its responder chain.
unsafe fn controller_of(view: &AnyObject) -> Option<Retained<AnyObject>> {
    unsafe {
        let mut next: Option<Retained<AnyObject>> = msg_send![view, nextResponder];
        while let Some(r) = next {
            let is_controller: bool = msg_send![&*r, isKindOfClass: class!(UIViewController)];
            if is_controller {
                return Some(r);
            }
            next = msg_send![&*r, nextResponder];
        }
        None
    }
}

/// The page's scroll view under `root`: the first (breadth first) at least
/// half as tall as `root`, so a row of chips scrolling sideways isn't taken.
unsafe fn page_scroll_view(root: &AnyObject) -> Option<Retained<AnyObject>> {
    unsafe {
        let bounds: NSRect = msg_send![root, bounds];
        let min_height = bounds.size.height / 2.0;
        let mut queue: Vec<Retained<AnyObject>> = vec![msg_send![root, self]];
        while !queue.is_empty() {
            let mut next = Vec::new();
            for v in queue {
                let subviews: Retained<objc2_foundation::NSArray<AnyObject>> =
                    msg_send![&*v, subviews];
                for child in subviews.iter() {
                    let scrolls: bool = msg_send![&*child, isKindOfClass: class!(UIScrollView)];
                    let hidden: bool = msg_send![&*child, isHidden];
                    if scrolls && !hidden {
                        let frame: NSRect = msg_send![&*child, frame];
                        if frame.size.height >= min_height {
                            return Some(child);
                        }
                    }
                    next.push(child);
                }
            }
            queue = next;
        }
        None
    }
}

struct ScrollEdge {
    view: Retained<EdgeView>,
}

impl NativeComponent for ScrollEdge {
    fn view(&self) -> &UIView {
        &self.view
    }

    fn set_prop(&mut self, name: &str, value: Option<&JsonValue>) {
        // The page's layout changed (`layout`): its scroll view is another,
        // which nothing else lays this view out again to find.
        if name == "layout" {
            self.view.attach();
            // SAFETY: UIView's own method, on the main thread.
            let _: () = unsafe { msg_send![&*self.view, setNeedsLayout] };
            return;
        }
        if name == "inset" {
            self.view.set_inset(value.and_then(JsonValue::as_bool).unwrap_or(false));
            return;
        }
        if name == "subtitle" {
            let text = value.and_then(JsonValue::as_str).filter(|t| !t.is_empty());
            self.view.set_subtitle(text.map(str::to_owned));
            return;
        }
        if name == "soft" {
            self.view.set_soft(value.and_then(JsonValue::as_bool).unwrap_or(false));
            return;
        }
        if name == "hard" {
            self.view.set_hard(value.and_then(JsonValue::as_bool).unwrap_or(false));
            return;
        }
        if name == "edge" {
            let edge = match value.and_then(JsonValue::as_str) {
                Some("top") => Some(Edge::Top),
                Some("bottom") => Some(Edge::Bottom),
                _ => None,
            };
            self.view.set_edge(edge);
        }
    }
}

impl Drop for ScrollEdge {
    fn drop(&mut self) {
        self.view.detach();
    }
}

pub fn register(components: &Components) {
    components.register(
        "lofu.scrollEdge",
        Rc::new(|_cx: ComponentContext| {
            let mtm = MainThreadMarker::new().expect("components are made on the main thread");
            Box::new(ScrollEdge {
                view: EdgeView::new(mtm),
            })
        }),
    );
}

/// Whether `lofu.scrollEdge` does anything here (iOS 26 and later).
pub fn available() -> bool {
    EdgeView::supported()
}

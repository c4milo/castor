//! What the workflow of create_workflow.zig works with. It is a module of its own, because oruga writes the workflow into the
//! cache of Zig, and a file there cannot import the files of castor.
const hormiga = @import("hormiga");

/// `Failed` ends the workflow. The `WorkList` of creation.zig has the reason.
pub const Run = hormiga.Run(error{Failed});
/// With `NotReady`, hormiga does the step again after a wait, which gets longer each time.
pub const Error = Run.Error || error{NotReady};

/// What castor does for a new resource, in this order.
pub const Step = enum { create, wait_until_ready, set_attributes };

/// The input of the workflow: the position of the resource in the `ResourceList`.
pub const Resource = struct { index: u32 };

/// Does the steps. hormiga can do a step again after it has ended, so each step must accept that.
pub const Worker = struct {
    context: *anyopaque,
    /// Returns null when the step must wait for its turn.
    do_step: *const fn (context: *anyopaque, step: Step, index: u32) ?Error!void,

    pub fn call(worker: *Worker, step: Step, index: u32) Call {
        return .{ .worker = worker, .step = step, .index = index };
    }
};

/// A step that hormiga can wait for.
pub const Call = struct {
    worker: *Worker,
    step: Step,
    index: u32,

    pub const WaitResult = Error!void;
    /// The step waits for no result of another step.
    pub const waits_for_promise = false;

    pub fn wait_poll(call: *Call) ?WaitResult {
        return call.worker.do_step(call.worker.context, call.step, call.index);
    }

    /// The client of castor blocks until it has the answer, so no request is open here.
    pub fn wait_stop(_: *Call) void {}
};

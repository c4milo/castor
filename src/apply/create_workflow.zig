//! How castor creates one resource. oruga translates this file during the build, so that many of these functions can wait at once
//! on one thread.
const await = @import("oruga").await;
const create_run = @import("create_run");

const Error = create_run.Error;
const Resource = create_run.Resource;
const Run = create_run.Run;
const Worker = create_run.Worker;

pub fn create(worker: *Worker, run: *Run, resource: Resource) Error!void {
    try await(run.step("create", worker.call(.create, resource.index)));
    try await(run.step("wait until ready", worker.call(.wait_until_ready, resource.index)));
    try await(run.step("set attributes", worker.call(.set_attributes, resource.index)));
}

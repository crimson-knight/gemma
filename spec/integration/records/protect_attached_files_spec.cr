require "./spec_helper"

# The same declaration supplies the live decisions, rules and this finite
# interpretation. Each one-bit file identity is allocated at most once.
module Gemma::Grant::ProtectAttachedFiles
  enum Move
    Attach
    Replace
    Remove
    Save
    Reload
    Dup
    Clone
    Delete
    BeginOuter
    BeginNested
    NestedCommit
    NestedRollback
    OuterCommit
    OuterRollback
    Cleanup
  end

  enum Fault
    None
    DeleteAtRelease
    ShareDuplicate
    SkipComparison
    IgnoreRetained
    IgnoreEnclosing
    IgnoreTemporary
    IgnoreIdentity
    IgnoreNew
    IgnoreMatch
  end

  INDEPENDENT = "Copies own their drafts and separate records own separate permanent files."
  WRITABLE    = "A new record or a matching edit can be saved."
  EMPTY       =   0_u8
  MISSING     = 128_u8
  record Handle, loaded : UInt8 = 1_u8, draft : UInt8? = nil
  record Inventory, row : UInt8 = 1_u8, duplicate : UInt8 = MISSING,
    stored : UInt8 = 1_u8, retired : UInt8 = EMPTY do
    def named : UInt8
      (row | duplicate) & ~MISSING
    end
  end

  record Facts, files : Inventory = Inventory.new, first : Handle = Handle.new,
    second : Handle = Handle.new, outer : Inventory? = nil, nested : Inventory? = nil,
    violation : String? = nil, next_file : UInt8 = 2_u8, expired_draft : Bool = true do
    def can_begin_nested? : Bool
      !outer.nil? && nested.nil?
    end
  end

  # Each transition changes one choice. The inventory of bytes is separate
  # from the row and snapshots, so losing bytes or leaking them is observable.
  def self.step(state : Facts, move : Move, second : Bool, fault : Fault) : Facts?
    result = case move
             when .attach?, .replace?, .remove?, .reload? then edit(state, move, second)
             when .save?                                  then save(state, second, fault)
             when .dup?, .clone?                          then copy_record(state, move, second, fault)
             when .delete?                                then delete(state, second)
             when .cleanup?                               then state.copy_with(expired_draft: false) if state.expired_draft
             else                                              transaction(state, move)
             end
    return unless result
    settle_retired_files(result, fault, move)
  end

  # Like the live commit callback, consider both prior and promoted files.
  # A promotion can be retained at one save and superseded at the next.
  private def self.settle_retired_files(state : Facts, fault : Fault, move : Move) : Facts
    files = state.files
    stored = files.stored
    enclosing = !state.outer.nil?
    {1_u8, 2_u8, 4_u8}.each do |file|
      next if (files.retired & file) == EMPTY
      retained = (files.named & file) != EMPTY
      early = fault.ignore_enclosing? || (fault.delete_at_release? && move.nested_commit?)
      stored &= ~file if can_delete?(enclosing && !early, retained && !fault.ignore_retained?)
    end
    state.copy_with(files: files.copy_with(stored: stored, retired: enclosing ? files.retired : EMPTY))
  end

  private def self.edit(state : Facts, move : Move, second : Bool) : Facts?
    files = state.files
    handle = second ? state.second : state.first
    visible = handle.draft || handle.loaded
    case move
    when .attach?, .replace?
      return if visible == MISSING || move.attach? != (visible == EMPTY)
      return if state.next_file > 4
      handle = handle.copy_with(draft: state.next_file)
    when .remove?
      return if {MISSING, EMPTY}.includes?(visible)
      handle = handle.copy_with(draft: EMPTY)
    when .reload?
      return if files.row == MISSING
      handle = Handle.new(files.row)
    end
    second ? state.copy_with(second: handle) : state.copy_with(first: handle)
  end

  private def self.save(state : Facts, second : Bool, fault : Fault) : Facts?
    files = state.files
    handle = second ? state.second : state.first
    return unless draft = handle.draft
    return if files.row == MISSING
    matches = files.row == handle.loaded
    unless fault.skip_comparison? || can_promote?(files.row == MISSING, matches && !fault.ignore_match?)
      return state.copy_with(violation: WRITABLE) if matches
      return
    end
    # The token for a draft represents new bytes, even when another
    # handle has saved since assignment.
    written = draft == EMPTY ? EMPTY : state.next_file
    return if written > 4
    state = state.copy_with(next_file: state.next_file << 1) unless written == EMPTY
    files = files.copy_with(row: written, stored: files.stored | written, retired: files.retired | handle.loaded | written)
    handle = Handle.new(written)
    second ? state.copy_with(files: files, second: handle) : state.copy_with(files: files, first: handle)
  end

  private def self.copy_record(state : Facts, move : Move, second : Bool, fault : Fault) : Facts?
    files = state.files
    handle = second ? state.second : state.first
    source = handle.draft || handle.loaded
    return if source == EMPTY || source == MISSING || files.row == MISSING
    fresh = move.dup?
    temporary = !handle.draft.nil?
    independent = needs_copy?(fresh && !fault.ignore_identity?, temporary && !fault.ignore_temporary?)
    if move.clone?
      # A clone retains the row identity. Replacing its source draft must
      # leave the clone readable, and a clean clone keeps the saved location.
      return state.copy_with(violation: INDEPENDENT) if temporary != independent
      return state
    end
    save_duplicate(state, source, independent, fault)
  end

  private def self.save_duplicate(state : Facts, source : UInt8, independent : Bool, fault : Fault) : Facts?
    files = state.files
    return if files.duplicate != MISSING || state.next_file > 4
    # The new row has no matching persisted column yet.
    unless can_promote?(files.duplicate == MISSING && !fault.ignore_new?, files.duplicate == source)
      return state.copy_with(violation: WRITABLE)
    end
    copy = independent && !fault.share_duplicate? ? state.next_file : source
    return state.copy_with(violation: INDEPENDENT) if !independent || fault.share_duplicate?
    files = files.copy_with(duplicate: copy, stored: files.stored | copy, retired: files.retired | copy)
    state.copy_with(files: files, next_file: state.next_file << 1)
  end

  private def self.delete(state : Facts, second : Bool) : Facts?
    files = state.files
    target = second ? files.duplicate : files.row
    return if target == MISSING
    files = second ? files.copy_with(duplicate: MISSING) : files.copy_with(row: MISSING)
    files = files.copy_with(retired: files.retired | target)
    state.copy_with(files: files)
  end

  private def self.transaction(state : Facts, move : Move) : Facts?
    files = state.files
    case move
    when .begin_outer?
      return state.copy_with(outer: files) unless state.outer
      return
    when .begin_nested?
      return state.copy_with(nested: files) if state.can_begin_nested?
      return
    when .nested_commit?, .nested_rollback?
      return unless boundary = state.nested
      files = boundary if move.nested_rollback?
      state = state.copy_with(nested: nil)
    when .outer_commit?, .outer_rollback?
      return if state.nested
      return unless boundary = state.outer
      files = boundary if move.outer_rollback?
      state = state.copy_with(outer: nil)
    end
    state.copy_with(files: files)
  end

  def self.broken_rule(before : Facts, after : Facts) : String?
    return after.violation if after.violation
    needed = after.files.named
    if boundary = after.outer
      needed |= boundary.named
    end
    if boundary = after.nested
      needed |= boundary.named
    end
    removed = before.files.stored & ~after.files.stored
    return KEEP unless (removed & needed) == EMPTY
    return PRESENT unless (after.files.named & ~after.files.stored) == EMPTY
    OWNED if !after.outer && after.files.stored != after.files.named
  end

  def self.walk(fault : Fault) : String?
    start = Time.instant
    queue = [Facts.new]
    visited = Set{queue.first}
    moves = 0_u64
    covered = Set(Move).new
    cursor = 0_u32
    while state = queue[cursor]?
      cursor += 1
      Move.values.each do |move|
        {false, true}.each do |second|
          break if second && move.value > Move::Delete.value
          next unless result = step(state, move, second, fault)
          moves += 1
          covered << move
          if failure = broken_rule(state, result)
            STDOUT.puts "\n#{fault}, #{move}: #{failure}"
            return failure
          end
          queue << result if visited.add?(result)
        end
      end
    end
    covered.size.should eq(Move.values.size)
    STDOUT.puts "\n#{visited.size} states, #{moves} moves in #{(Time.instant - start).total_seconds.round(3)} seconds"
    nil
  end
end

describe Gemma::Grant::ProtectAttachedFiles do
  it "checks every reachable state and identifies the exact rule each fault breaks" do
    rules = Gemma::Grant::ProtectAttachedFiles
    rules.walk(:none).should be_nil
    rules.walk(:delete_at_release).should eq(Gemma::Grant::ProtectAttachedFiles::KEEP)
    rules.walk(:share_duplicate).should eq(Gemma::Grant::ProtectAttachedFiles::INDEPENDENT)
    rules.walk(:ignore_identity).should eq(Gemma::Grant::ProtectAttachedFiles::INDEPENDENT)
    rules.walk(:ignore_temporary).should eq(Gemma::Grant::ProtectAttachedFiles::INDEPENDENT)
    rules.walk(:ignore_new).should eq(Gemma::Grant::ProtectAttachedFiles::WRITABLE)
    rules.walk(:ignore_match).should eq(Gemma::Grant::ProtectAttachedFiles::WRITABLE)
    rules.walk(:ignore_retained).should eq(Gemma::Grant::ProtectAttachedFiles::PRESENT)
    rules.walk(:ignore_enclosing).should eq(Gemma::Grant::ProtectAttachedFiles::KEEP)
    rules.walk(:skip_comparison).should eq(Gemma::Grant::ProtectAttachedFiles::OWNED)
  end
end

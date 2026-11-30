-- GraphQL queries and mutations for PR review.

local M = {}

M.QUERY_PR_DETAILS = [[
  query($owner: String!, $name: String!, $number: Int!) {
    repository(owner: $owner, name: $name) {
      pullRequest(number: $number) {
        id
        number
        title
        state
        baseRefName
        baseRefOid
        headRefName
        headRefOid
        headRepository {
          owner { login }
          name
        }
        files(first: 100) {
          nodes {
            path
            additions
            deletions
            changeType
            viewerViewedState
          }
        }
        reviewThreads(first: 100) {
          nodes {
            id
            isResolved
            isOutdated
            line
            originalLine
            startLine
            originalStartLine
            diffSide
            path
            comments(first: 50) {
              nodes {
                id
                body
                author {
                  login
                }
                createdAt
                viewerCanUpdate
                viewerCanDelete
                lastEditedAt
                pullRequestReview {
                  id
                  state
                }
                reactionGroups {
                  content
                  reactors(first: 0) {
                    totalCount
                  }
                }
              }
            }
          }
        }
        reviews(first: 10, states: PENDING) {
          nodes {
            id
            state
          }
        }
      }
    }
  }
]]

M.QUERY_REVIEW_THREADS = [[
  query($owner: String!, $name: String!, $number: Int!) {
    repository(owner: $owner, name: $name) {
      pullRequest(number: $number) {
        reviewThreads(first: 100) {
          nodes {
            id
            isResolved
            isOutdated
            line
            originalLine
            startLine
            originalStartLine
            diffSide
            path
            comments(first: 50) {
              nodes {
                id
                body
                author {
                  login
                }
                createdAt
                viewerCanUpdate
                viewerCanDelete
                lastEditedAt
                pullRequestReview {
                  id
                  state
                }
                reactionGroups {
                  content
                  reactors(first: 0) {
                    totalCount
                  }
                }
              }
            }
          }
        }
        reviews(first: 10, states: PENDING) {
          nodes {
            id
            state
          }
        }
      }
    }
  }
]]

M.MUTATION_START_REVIEW = [[
  mutation($pullRequestId: ID!) {
    addPullRequestReview(input: {pullRequestId: $pullRequestId}) {
      pullRequestReview {
        id
        state
      }
    }
  }
]]

M.MUTATION_CREATE_AND_SUBMIT_REVIEW = [[
  mutation($pullRequestId: ID!, $event: PullRequestReviewEvent!, $body: String) {
    addPullRequestReview(input: {pullRequestId: $pullRequestId, event: $event, body: $body}) {
      pullRequestReview {
        id
        state
      }
    }
  }
]]

M.MUTATION_SUBMIT_REVIEW = [[
  mutation($reviewId: ID!, $event: PullRequestReviewEvent!, $body: String) {
    submitPullRequestReview(input: {pullRequestReviewId: $reviewId, event: $event, body: $body}) {
      pullRequestReview {
        id
        state
      }
    }
  }
]]

M.MUTATION_ADD_REVIEW_THREAD = [[
  mutation($pullRequestId: ID!, $body: String!, $path: String!, $line: Int!, $side: DiffSide!, $startLine: Int, $startSide: DiffSide, $pullRequestReviewId: ID) {
    addPullRequestReviewThread(input: {
      pullRequestId: $pullRequestId,
      body: $body,
      path: $path,
      line: $line,
      side: $side,
      startLine: $startLine,
      startSide: $startSide,
      pullRequestReviewId: $pullRequestReviewId
    }) {
      thread {
        id
        isResolved
        line
        startLine
        diffSide
        path
        comments(first: 50) {
          nodes {
            id
            body
            author {
              login
            }
            createdAt
            viewerCanUpdate
            viewerCanDelete
            lastEditedAt
            pullRequestReview {
              id
              state
            }
          }
        }
      }
    }
  }
]]

M.MUTATION_ADD_REVIEW_COMMENT = [[
  mutation($pullRequestReviewId: ID!, $threadId: ID!, $body: String!) {
    addPullRequestReviewComment(input: {
      pullRequestReviewId: $pullRequestReviewId,
      inReplyTo: $threadId,
      body: $body
    }) {
      comment {
        id
        body
        author {
          login
        }
        createdAt
      }
    }
  }
]]

M.MUTATION_RESOLVE_THREAD = [[
  mutation($threadId: ID!) {
    resolveReviewThread(input: {threadId: $threadId}) {
      thread {
        id
        isResolved
      }
    }
  }
]]

M.MUTATION_UNRESOLVE_THREAD = [[
  mutation($threadId: ID!) {
    unresolveReviewThread(input: {threadId: $threadId}) {
      thread {
        id
        isResolved
      }
    }
  }
]]

-- One request that marks (or unmarks) `count` files viewed. GitHub has no
-- batch mutation, so each file gets an aliased field; paths go in $path0..N.
function M.mutation_set_viewed(count, viewed)
  local field = viewed and "markFileAsViewed" or "unmarkFileAsViewed"
  local params, fields = { "$pullRequestId: ID!" }, {}
  for i = 0, count - 1 do
    params[#params + 1] = string.format("$path%d: String!", i)
    fields[#fields + 1] = string.format(
      "  f%d: %s(input: {pullRequestId: $pullRequestId, path: $path%d}) { clientMutationId }", i, field, i)
  end
  return string.format("mutation(%s) {\n%s\n}", table.concat(params, ", "), table.concat(fields, "\n"))
end

M.MUTATION_MARK_FILE_VIEWED = [[
  mutation($pullRequestId: ID!, $path: String!) {
    markFileAsViewed(input: {pullRequestId: $pullRequestId, path: $path}) {
      pullRequest {
        id
      }
    }
  }
]]

M.MUTATION_UNMARK_FILE_VIEWED = [[
  mutation($pullRequestId: ID!, $path: String!) {
    unmarkFileAsViewed(input: {pullRequestId: $pullRequestId, path: $path}) {
      pullRequest {
        id
      }
    }
  }
]]

M.MUTATION_DELETE_REVIEW = [[
  mutation($pullRequestReviewId: ID!) {
    deletePullRequestReview(input: {pullRequestReviewId: $pullRequestReviewId}) {
      pullRequestReview {
        id
        state
      }
    }
  }
]]

M.MUTATION_UPDATE_COMMENT = [[
  mutation($pullRequestReviewCommentId: ID!, $body: String!) {
    updatePullRequestReviewComment(input: {pullRequestReviewCommentId: $pullRequestReviewCommentId, body: $body}) {
      pullRequestReviewComment {
        id
      }
    }
  }
]]

M.MUTATION_DELETE_COMMENT = [[
  mutation($id: ID!) {
    deletePullRequestReviewComment(input: {id: $id}) {
      pullRequestReview {
        id
      }
    }
  }
]]

return M
